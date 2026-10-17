-- CashPulse finance-role RLS hardening.
-- Run after the base cashflow schema and company/profile tables exist.
-- Employees remain members of the workspace but cannot query or mutate
-- company-wide financial tables directly through the Supabase client.

BEGIN;

CREATE OR REPLACE FUNCTION public.is_cashflow_finance()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = auth.uid()
          AND company_id = public.my_company_id()
          AND lower(coalesce(role, '')) IN ('owner', 'admin', 'finance')
    );
$$;

REVOKE ALL ON FUNCTION public.is_cashflow_finance() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_cashflow_finance() TO authenticated;

DROP POLICY IF EXISTS cashflow_admin_all ON public.cashflow_entities;
CREATE POLICY cashflow_finance_all ON public.cashflow_entities
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_bills_all ON public.cashflow_bills;
CREATE POLICY cashflow_bills_finance_all ON public.cashflow_bills
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_invoices_all ON public.cashflow_invoices;
CREATE POLICY cashflow_invoices_finance_all ON public.cashflow_invoices
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_transactions_all ON public.cashflow_transactions;
CREATE POLICY cashflow_transactions_finance_all ON public.cashflow_transactions
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_petty_cash_all ON public.cashflow_petty_cash;
CREATE POLICY cashflow_petty_cash_finance_all ON public.cashflow_petty_cash
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_bank_runs_all ON public.cashflow_bank_reconcile_runs;
CREATE POLICY cashflow_bank_runs_finance_all ON public.cashflow_bank_reconcile_runs
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_bank_rows_all ON public.cashflow_bank_reconcile_rows;
CREATE POLICY cashflow_bank_rows_finance_all ON public.cashflow_bank_reconcile_rows
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

DROP POLICY IF EXISTS cashflow_period_close_all ON public.cashflow_period_close;
CREATE POLICY cashflow_period_close_finance_all ON public.cashflow_period_close
    FOR ALL TO authenticated
    USING (public.is_cashflow_finance() AND company_id = public.my_company_id())
    WITH CHECK (public.is_cashflow_finance() AND company_id = public.my_company_id());

COMMIT;
