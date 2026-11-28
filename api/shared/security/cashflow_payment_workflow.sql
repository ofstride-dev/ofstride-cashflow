-- Idempotent collections/payments and audited corrections for manual payments.
BEGIN;

ALTER TABLE public.cashflow_transactions
  ADD COLUMN IF NOT EXISTS idempotency_key UUID,
  ADD COLUMN IF NOT EXISTS voided_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS voided_by UUID REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS void_reason TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS cashflow_transactions_company_idempotency_key
  ON public.cashflow_transactions(company_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.cashflow_invoices
  ADD COLUMN IF NOT EXISTS status_before_payment TEXT;
ALTER TABLE public.cashflow_bills
  ADD COLUMN IF NOT EXISTS status_before_payment TEXT;

CREATE TABLE IF NOT EXISTS public.cashflow_payment_changes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  transaction_id UUID REFERENCES public.cashflow_transactions(id) ON DELETE SET NULL,
  action TEXT NOT NULL CHECK (action IN ('updated', 'cancelled')),
  actor_id UUID NOT NULL REFERENCES auth.users(id),
  reason TEXT NOT NULL,
  before_data JSONB NOT NULL,
  after_data JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.cashflow_payment_changes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.cashflow_payment_changes FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.cashflow_payment_changes TO service_role;

CREATE OR REPLACE FUNCTION public.create_cashflow_payment(
  p_company_id UUID,
  p_actor_id UUID,
  p_document_type TEXT,
  p_document_id UUID,
  p_amount NUMERIC,
  p_payment_mode TEXT,
  p_reference_no TEXT,
  p_transaction_date DATE,
  p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_document RECORD;
  v_existing public.cashflow_transactions%ROWTYPE;
  v_transaction public.cashflow_transactions%ROWTYPE;
  v_gross NUMERIC;
  v_paid NUMERIC;
  v_status TEXT;
  v_table TEXT;
BEGIN
  IF p_document_type IS NULL OR p_document_type NOT IN ('invoice', 'bill') THEN
    RAISE EXCEPTION 'Document type must be invoice or bill';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount <> ROUND(p_amount, 2)
    OR p_payment_mode IS NULL OR p_payment_mode NOT IN ('cash', 'neft_rtgs_imps', 'upi', 'cheque', 'card', 'other') THEN
    RAISE EXCEPTION 'A positive amount with at most two decimal places and a supported payment mode are required';
  END IF;
  IF p_idempotency_key IS NULL THEN RAISE EXCEPTION 'Idempotency key is required'; END IF;

  IF p_document_type = 'invoice' THEN
    SELECT id, amount, gst_amount, status, status_before_payment
      INTO v_document
      FROM public.cashflow_invoices
      WHERE company_id = p_company_id AND id = p_document_id
      FOR UPDATE;
    v_gross := COALESCE(v_document.amount, 0) + COALESCE(v_document.gst_amount, 0);
    v_table := 'cashflow_invoices';
  ELSE
    SELECT id, amount, gst_amount, status, status_before_payment
      INTO v_document
      FROM public.cashflow_bills
      WHERE company_id = p_company_id AND id = p_document_id
      FOR UPDATE;
    v_gross := COALESCE(v_document.amount, 0);
    v_table := 'cashflow_bills';
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment parent resource not found'; END IF;

  SELECT * INTO v_existing
    FROM public.cashflow_transactions
    WHERE company_id = p_company_id AND idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF (p_document_type = 'invoice' AND v_existing.invoice_id IS DISTINCT FROM p_document_id)
      OR (p_document_type = 'bill' AND v_existing.bill_id IS DISTINCT FROM p_document_id)
      OR v_existing.amount IS DISTINCT FROM p_amount
      OR v_existing.payment_mode IS DISTINCT FROM p_payment_mode
      OR v_existing.created_by IS DISTINCT FROM p_actor_id
      OR COALESCE(v_existing.reference_no, '') IS DISTINCT FROM COALESCE(p_reference_no, '') THEN
      RAISE EXCEPTION 'Idempotency key was already used for a different payment';
    END IF;
    SELECT COALESCE(SUM(amount), 0) INTO v_paid
      FROM public.cashflow_transactions
      WHERE company_id = p_company_id
        AND (CASE WHEN p_document_type = 'invoice' THEN invoice_id ELSE bill_id END) = p_document_id
        AND voided_at IS NULL;
    RETURN jsonb_build_object(
      'transaction', to_jsonb(v_existing),
      'document_status', v_document.status,
      'total_paid', v_paid,
      'gross_amount', v_gross,
      'replayed', true
    );
  END IF;

  IF LOWER(COALESCE(v_document.status::TEXT, '')) = 'cancelled' THEN
    RAISE EXCEPTION 'This document cannot accept another payment';
  END IF;
  SELECT COALESCE(SUM(amount), 0) INTO v_paid
    FROM public.cashflow_transactions
    WHERE company_id = p_company_id
      AND (CASE WHEN p_document_type = 'invoice' THEN invoice_id ELSE bill_id END) = p_document_id
      AND voided_at IS NULL;
  IF p_amount > GREATEST(v_gross - v_paid, 0) THEN
    RAISE EXCEPTION 'Payment amount cannot exceed the remaining balance due';
  END IF;

  INSERT INTO public.cashflow_transactions (
    company_id, invoice_id, bill_id, transaction_date, amount,
    transaction_type, payment_mode, reference_no, category, created_by, idempotency_key
  ) VALUES (
    p_company_id,
    CASE WHEN p_document_type = 'invoice' THEN p_document_id ELSE NULL END,
    CASE WHEN p_document_type = 'bill' THEN p_document_id ELSE NULL END,
    COALESCE(p_transaction_date, CURRENT_DATE),
    p_amount,
    CASE WHEN p_document_type = 'invoice' THEN 'INFLOW' ELSE 'OUTFLOW' END,
    p_payment_mode,
    COALESCE(p_reference_no, ''),
    'Uncategorized',
    p_actor_id,
    p_idempotency_key
  )
  RETURNING * INTO v_transaction;

  v_paid := v_paid + p_amount;
  v_status := v_document.status;
  IF v_gross > 0 AND v_paid >= v_gross AND LOWER(COALESCE(v_status, '')) <> 'paid' THEN
    EXECUTE format(
      'UPDATE public.%I SET status_before_payment = status, status = %L WHERE company_id = $1 AND id = $2',
      v_table, 'paid'
    ) USING p_company_id, p_document_id;
    v_status := 'paid';
  END IF;

  RETURN jsonb_build_object(
    'transaction', to_jsonb(v_transaction),
    'document_status', v_status,
    'total_paid', v_paid,
    'gross_amount', v_gross,
    'replayed', false
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.update_cashflow_payment(
  p_company_id UUID,
  p_actor_id UUID,
  p_transaction_id UUID,
  p_amount NUMERIC,
  p_payment_mode TEXT,
  p_reference_no TEXT,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_transaction public.cashflow_transactions%ROWTYPE;
  v_before JSONB;
  v_after JSONB;
  v_document RECORD;
  v_document_type TEXT;
  v_document_id UUID;
  v_table TEXT;
  v_gross NUMERIC;
  v_paid NUMERIC;
  v_status TEXT;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount <> ROUND(p_amount, 2)
    OR p_payment_mode IS NULL OR p_payment_mode NOT IN ('cash', 'neft_rtgs_imps', 'upi', 'cheque', 'card', 'other') THEN
    RAISE EXCEPTION 'A positive amount with at most two decimal places and a supported payment mode are required';
  END IF;
  IF LENGTH(BTRIM(COALESCE(p_reason, ''))) < 3 THEN RAISE EXCEPTION 'A correction reason of at least 3 characters is required'; END IF;

  SELECT * INTO v_transaction FROM public.cashflow_transactions
    WHERE company_id = p_company_id AND id = p_transaction_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  IF v_transaction.voided_at IS NOT NULL THEN RAISE EXCEPTION 'Cancelled payments cannot be edited'; END IF;
  IF v_transaction.payment_mode = 'tally' OR v_transaction.tally_remote_id IS NOT NULL OR v_transaction.tally_voucher_number IS NOT NULL THEN
    RAISE EXCEPTION 'Tally-imported payments must be corrected in Tally';
  END IF;

  v_document_type := CASE WHEN v_transaction.invoice_id IS NOT NULL THEN 'invoice' ELSE 'bill' END;
  v_document_id := COALESCE(v_transaction.invoice_id, v_transaction.bill_id);
  v_table := CASE WHEN v_document_type = 'invoice' THEN 'cashflow_invoices' ELSE 'cashflow_bills' END;
  IF v_document_type = 'invoice' THEN
    SELECT id, amount, gst_amount, status, status_before_payment INTO v_document
      FROM public.cashflow_invoices WHERE company_id = p_company_id AND id = v_document_id FOR UPDATE;
    v_gross := COALESCE(v_document.amount, 0) + COALESCE(v_document.gst_amount, 0);
  ELSE
    SELECT id, amount, gst_amount, status, status_before_payment INTO v_document
      FROM public.cashflow_bills WHERE company_id = p_company_id AND id = v_document_id FOR UPDATE;
    v_gross := COALESCE(v_document.amount, 0);
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment parent resource not found'; END IF;

  SELECT COALESCE(SUM(amount), 0) INTO v_paid
    FROM public.cashflow_transactions
    WHERE company_id = p_company_id
      AND (CASE WHEN v_document_type = 'invoice' THEN invoice_id ELSE bill_id END) = v_document_id
      AND voided_at IS NULL AND id <> p_transaction_id;
  IF p_amount > GREATEST(v_gross - v_paid, 0) THEN
    RAISE EXCEPTION 'Payment amount cannot exceed the remaining balance due';
  END IF;

  v_before := to_jsonb(v_transaction);
  UPDATE public.cashflow_transactions
    SET amount = p_amount, payment_mode = p_payment_mode, reference_no = COALESCE(p_reference_no, '')
    WHERE id = p_transaction_id RETURNING * INTO v_transaction;
  v_after := to_jsonb(v_transaction);
  INSERT INTO public.cashflow_payment_changes
    (company_id, transaction_id, action, actor_id, reason, before_data, after_data)
    VALUES (p_company_id, p_transaction_id, 'updated', p_actor_id, BTRIM(p_reason), v_before, v_after);

  SELECT COALESCE(SUM(amount), 0) INTO v_paid
    FROM public.cashflow_transactions
    WHERE company_id = p_company_id
      AND (CASE WHEN v_document_type = 'invoice' THEN invoice_id ELSE bill_id END) = v_document_id
      AND voided_at IS NULL;
  v_status := v_document.status;
  IF v_gross > 0 AND v_paid >= v_gross AND LOWER(COALESCE(v_status, '')) <> 'paid' THEN
    EXECUTE format('UPDATE public.%I SET status_before_payment = status, status = %L WHERE company_id = $1 AND id = $2', v_table, 'paid')
      USING p_company_id, v_document_id;
    v_status := 'paid';
  ELSIF v_paid < v_gross AND LOWER(COALESCE(v_status, '')) = 'paid' THEN
    EXECUTE format('UPDATE public.%I SET status = COALESCE(NULLIF(BTRIM(status_before_payment), %L), %L), status_before_payment = NULL WHERE company_id = $1 AND id = $2', v_table, '', 'pending')
      USING p_company_id, v_document_id;
    v_status := COALESCE(NULLIF(BTRIM(v_document.status_before_payment), ''), 'pending');
  END IF;
  RETURN jsonb_build_object('transaction', to_jsonb(v_transaction), 'document_status', v_status, 'total_paid', v_paid, 'gross_amount', v_gross);
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_cashflow_payment(
  p_company_id UUID,
  p_actor_id UUID,
  p_transaction_id UUID,
  p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_transaction public.cashflow_transactions%ROWTYPE;
  v_before JSONB;
  v_after JSONB;
  v_document RECORD;
  v_document_type TEXT;
  v_document_id UUID;
  v_table TEXT;
  v_gross NUMERIC;
  v_paid NUMERIC;
  v_status TEXT;
BEGIN
  IF LENGTH(BTRIM(COALESCE(p_reason, ''))) < 3 THEN RAISE EXCEPTION 'A correction reason of at least 3 characters is required'; END IF;
  SELECT * INTO v_transaction FROM public.cashflow_transactions
    WHERE company_id = p_company_id AND id = p_transaction_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  IF v_transaction.voided_at IS NOT NULL THEN
    RETURN jsonb_build_object('transaction', to_jsonb(v_transaction), 'already_cancelled', true);
  END IF;
  IF v_transaction.payment_mode = 'tally' OR v_transaction.tally_remote_id IS NOT NULL OR v_transaction.tally_voucher_number IS NOT NULL THEN
    RAISE EXCEPTION 'Tally-imported payments must be corrected in Tally';
  END IF;

  v_document_type := CASE WHEN v_transaction.invoice_id IS NOT NULL THEN 'invoice' ELSE 'bill' END;
  v_document_id := COALESCE(v_transaction.invoice_id, v_transaction.bill_id);
  v_table := CASE WHEN v_document_type = 'invoice' THEN 'cashflow_invoices' ELSE 'cashflow_bills' END;
  IF v_document_type = 'invoice' THEN
    SELECT id, amount, gst_amount, status, status_before_payment INTO v_document
      FROM public.cashflow_invoices WHERE company_id = p_company_id AND id = v_document_id FOR UPDATE;
    v_gross := COALESCE(v_document.amount, 0) + COALESCE(v_document.gst_amount, 0);
  ELSE
    SELECT id, amount, gst_amount, status, status_before_payment INTO v_document
      FROM public.cashflow_bills WHERE company_id = p_company_id AND id = v_document_id FOR UPDATE;
    v_gross := COALESCE(v_document.amount, 0);
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment parent resource not found'; END IF;

  v_before := to_jsonb(v_transaction);
  UPDATE public.cashflow_transactions
    SET voided_at = now(), voided_by = p_actor_id, void_reason = BTRIM(p_reason)
    WHERE id = p_transaction_id RETURNING * INTO v_transaction;
  v_after := to_jsonb(v_transaction);
  INSERT INTO public.cashflow_payment_changes
    (company_id, transaction_id, action, actor_id, reason, before_data, after_data)
    VALUES (p_company_id, p_transaction_id, 'cancelled', p_actor_id, BTRIM(p_reason), v_before, v_after);

  SELECT COALESCE(SUM(amount), 0) INTO v_paid
    FROM public.cashflow_transactions
    WHERE company_id = p_company_id
      AND (CASE WHEN v_document_type = 'invoice' THEN invoice_id ELSE bill_id END) = v_document_id
      AND voided_at IS NULL;
  v_status := v_document.status;
  IF v_paid < v_gross AND LOWER(COALESCE(v_status, '')) = 'paid' THEN
    EXECUTE format('UPDATE public.%I SET status = COALESCE(NULLIF(BTRIM(status_before_payment), %L), %L), status_before_payment = NULL WHERE company_id = $1 AND id = $2', v_table, '', 'pending')
      USING p_company_id, v_document_id;
    v_status := COALESCE(NULLIF(BTRIM(v_document.status_before_payment), ''), 'pending');
  END IF;
  RETURN jsonb_build_object('transaction', to_jsonb(v_transaction), 'document_status', v_status, 'total_paid', v_paid, 'gross_amount', v_gross);
END;
$$;

REVOKE ALL ON FUNCTION public.create_cashflow_payment(UUID, UUID, TEXT, UUID, NUMERIC, TEXT, TEXT, DATE, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.update_cashflow_payment(UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.cancel_cashflow_payment(UUID, UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_cashflow_payment(UUID, UUID, TEXT, UUID, NUMERIC, TEXT, TEXT, DATE, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION public.update_cashflow_payment(UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.cancel_cashflow_payment(UUID, UUID, UUID, TEXT) TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
