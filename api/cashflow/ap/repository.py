from datetime import date, datetime
from shared.tenant import TenantContext


class MissingTableError(RuntimeError):
    """Raised when a Supabase query targets a table that does not exist."""


def is_missing_table_error(exc: BaseException) -> bool:
    lowered = str(exc or "").lower()
    return "pgrst205" in lowered or "could not find the table" in lowered


class APRepository:
    """Tenant-scoped read and related-resource access for Accounts Payable.

    Wraps read and related-resource paths so every query and mutation is scoped
    to the verified ``TenantContext.company_id`` and preserves the adapter's
    response shape.
    """

    def __init__(self, client):
        self._client = client

    def list_bills(self, context: TenantContext):
        """List bills with their vendor, scoped to the tenant company.

        Returns the raw result object (``.data`` holds the rows). Raises
        ``MissingTableError`` for a missing/unmigrated table so callers can
        fall back to an empty payload without leaking database details.
        """
        try:
            query = (
                self._client.table("cashflow_bills")
                .select("*, cashflow_entities(id, name, gstin, msme_category)")
                .eq("company_id", context.company_id)
            )
            if context.role == "employee":
                query = query.eq("created_by", context.user_id)
            response = query.order("created_at", desc=True).execute()
            bill_ids = [row.get("id") for row in (response.data or []) if row.get("id")]
            payments = self._client.table("cashflow_transactions").select("id,bill_id,amount,payment_mode,transaction_date,reference_no,created_by,voided_at,void_reason,tally_remote_id,tally_voucher_number").eq("company_id", context.company_id).in_("bill_id", bill_ids).execute() if bill_ids else None
            payment_rows = (payments.data if payments else []) or []
            payment_ids = [row.get("id") for row in payment_rows if row.get("id")]
            changes = self._client.table("cashflow_payment_changes").select("transaction_id,action,reason,before_data,after_data,created_at").eq("company_id", context.company_id).in_("transaction_id", payment_ids).order("created_at").execute() if payment_ids else None
            change_history = {}
            for change in (changes.data if changes else []) or []:
                change_history.setdefault(change.get("transaction_id"), []).append(change)
            for payment in payment_rows:
                payment["change_history"] = change_history.get(payment.get("id"), [])
            paid = {}
            for row in payment_rows:
                if row.get("voided_at"):
                    continue
                paid[row.get("bill_id")] = paid.get(row.get("bill_id"), 0) + float(row.get("amount") or 0)
            for row in response.data or []:
                # AP amount is stored as the gross bill value (net + GST).
                gross = float(row.get("amount") or 0)
                paid_amount = round(paid.get(row.get("id"), 0), 2)
                row["paid_amount"] = paid_amount
                row["balance_due"] = round(max(gross - paid_amount, 0), 2)
                row["payment_history"] = [item for item in ((payments.data if payments else []) or []) if item.get("bill_id") == row.get("id")]
                row.update(self._aging(row.get("due_date"), row["balance_due"], row.get("status"), paid_amount))
            return response
        except Exception as exc:
            if is_missing_table_error(exc):
                raise MissingTableError(str(exc)) from exc
            raise

    @staticmethod
    def _aging(due_date, balance_due, status, paid_amount=0):
        if str(status or "").lower() == "paid" or balance_due <= 0:
            return {"aging_category": "Paid", "aging_label": "Paid", "status_label": "Paid", "days_overdue": 0}
        try:
            due = datetime.strptime(str(due_date)[:10], "%Y-%m-%d").date()
        except (TypeError, ValueError):
            label = "Due date unavailable"
            return {"aging_category": "Not Due", "aging_label": label, "status_label": f"Partially Paid · {label}" if paid_amount > 0 else label, "days_overdue": 0}
        days = (due - date.today()).days
        if days < 0:
            label = f"Overdue by {abs(days)} days"
            return {"aging_category": "Overdue", "aging_label": label, "status_label": f"Partially Paid · {label}" if paid_amount > 0 else label, "days_overdue": abs(days)}
        if days <= 7:
            label = f"Due in {days} days"
            return {"aging_category": "Due Soon", "aging_label": label, "status_label": f"Partially Paid · {label}" if paid_amount > 0 else label, "days_overdue": 0}
        label = "Not due"
        return {"aging_category": "Not Due", "aging_label": label, "status_label": f"Partially Paid · {label}" if paid_amount > 0 else label, "days_overdue": 0}

    def get_or_create_vendor(self, context: TenantContext, vendor_name, gstin=None):
        """Return an existing vendor id or create one, scoped to the tenant.

        The vendor lookup and any insert are both filtered by
        ``context.company_id`` so a tenant can never resolve or mutate a vendor
        that belongs to another company.
        """
        vendor_name = (vendor_name or "").strip() or "Unassigned Vendor"

        res = (
            self._client.table("cashflow_entities")
            .select("id")
            .eq("company_id", context.company_id)
            .eq("name", vendor_name)
            .eq("entity_type", "vendor")
            .execute()
        )
        if res.data and len(res.data) > 0:
            return res.data[0]["id"]

        new_vendor = {
            "name": vendor_name,
            "company_id": context.company_id,
            "entity_type": "vendor",
            "gstin": gstin if gstin else None,
            "msme_registered": False,
            "msme_category": "none",
        }
        v_res = self._client.table("cashflow_entities").insert(new_vendor).execute()
        return v_res.data[0]["id"]