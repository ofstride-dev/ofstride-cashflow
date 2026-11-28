-- Daily expense claims with itemized amounts and a database-maintained total.
BEGIN;

ALTER TABLE public.expenses
  ADD COLUMN IF NOT EXISTS line_items jsonb NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE public.expenses DROP CONSTRAINT IF EXISTS expenses_category_check;
ALTER TABLE public.expenses ADD CONSTRAINT expenses_category_check CHECK (category IN (
  'Meals & Entertainment', 'Travel & Transport', 'Travel Stay', 'Office Supplies',
  'Equipment & Hardware', 'Software & Subscriptions', 'Utilities & Telecom',
  'Repairs & Maintenance', 'Marketing & Promotion', 'Taxes & Compliance',
  'Health & Safety', 'Logistics & Courier', 'Other Operating Expenses',
  'Multiple Categories'
));

CREATE OR REPLACE FUNCTION public.sync_expense_line_item_total()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $$
DECLARE
  v_total numeric;
BEGIN
  IF jsonb_typeof(NEW.line_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Expense line items must be a JSON array';
  END IF;

  IF jsonb_array_length(NEW.line_items) > 0 THEN
    IF EXISTS (
      SELECT 1
      FROM jsonb_array_elements(NEW.line_items) AS line_item(item)
      WHERE jsonb_typeof(item) <> 'object'
        OR NULLIF(BTRIM(item->>'category'), '') IS NULL
        OR NULLIF(BTRIM(item->>'description'), '') IS NULL
        OR CASE
          WHEN COALESCE(item->>'amount', '') ~ '^[0-9]+([.][0-9]{1,2})?$'
            THEN (item->>'amount')::numeric <= 0
          ELSE TRUE
        END
    ) THEN
      RAISE EXCEPTION 'Each expense line item must have a category, description, and positive amount';
    END IF;

    SELECT SUM((item->>'amount')::numeric)
    INTO v_total
    FROM jsonb_array_elements(NEW.line_items) AS line_item(item);

    NEW.amount := ROUND(v_total, 2);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS expenses_sync_line_item_total ON public.expenses;
CREATE TRIGGER expenses_sync_line_item_total
  BEFORE INSERT OR UPDATE OF line_items, amount ON public.expenses
  FOR EACH ROW EXECUTE FUNCTION public.sync_expense_line_item_total();

CREATE OR REPLACE FUNCTION public.update_expense_claim(p_expense_id uuid, p_claim jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_status text;
  v_company_id uuid;
  v_row public.expenses;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  SELECT status, company_id INTO v_status, v_company_id
    FROM public.expenses
    WHERE id = p_expense_id AND user_id = v_user_id
    FOR UPDATE;
  IF v_company_id IS NULL THEN RAISE EXCEPTION 'Claim not found or not owned by the current user'; END IF;
  IF v_status NOT IN ('draft', 'pending', 'submitted') THEN
    RAISE EXCEPTION 'Only draft, pending, or submitted claims can be edited';
  END IF;

  UPDATE public.expenses
  SET amount = (p_claim->>'amount')::numeric,
    line_items = CASE
      WHEN jsonb_typeof(p_claim->'line_items') = 'array' THEN p_claim->'line_items'
      ELSE line_items
    END,
    spend_date = (p_claim->>'spend_date')::date,
    category = p_claim->>'category',
    description = p_claim->>'description',
    client_project = NULLIF(p_claim->>'client_project',''),
    has_invoice = COALESCE((p_claim->>'has_invoice')::boolean, false),
    supplier_gstin = NULLIF(p_claim->>'supplier_gstin',''),
    invoice_number = NULLIF(p_claim->>'invoice_number',''),
    taxable_value = NULLIF(p_claim->>'taxable_value','')::numeric,
    cgst = NULLIF(p_claim->>'cgst','')::numeric,
    sgst = NULLIF(p_claim->>'sgst','')::numeric,
    igst = NULLIF(p_claim->>'igst','')::numeric,
    updated_at = now()
  WHERE id = p_expense_id AND user_id = v_user_id
  RETURNING * INTO v_row;

  RETURN to_jsonb(v_row);
END;
$$;

REVOKE ALL ON FUNCTION public.update_expense_claim(uuid, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.update_expense_claim(uuid, jsonb) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
