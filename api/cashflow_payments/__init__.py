import azure.functions as func
from shared.admin_auth import identity_can_access_record, require_cashflow_tenant
from shared.api_contract import create_response
from shared.tenant import audit
from cashflow.payments import PaymentsRepository, MissingTableError


def _body(req):
    try:
        return req.get_json()
    except (TypeError, ValueError):
        return None


def _amount(value):
    try:
        amount = float(value)
    except (TypeError, ValueError):
        return None
    return amount if amount > 0 else None


PAYMENT_MODES = {"cash", "neft_rtgs_imps", "upi", "cheque", "card", "other"}

def main(req: func.HttpRequest) -> func.HttpResponse:
    action = req.route_params.get("action")
    auth = require_cashflow_tenant(req)
    if not auth["ok"]:
        return create_response(auth["status_code"], False, error=auth["error"])

    context = auth.get("tenant")
    if context is None:
        return create_response(403, False, error="Cashflow workspace membership is required.")

    try:
        client = __import__("shared.db", fromlist=["get_supabase_client"]).get_supabase_client()
        repository = PaymentsRepository(client)
    except Exception:
        return create_response(503, False, error="Cashflow payments are temporarily unavailable.")

    if req.method == "GET" and (not action or action == "list"):
        try:
            result = repository.list_transactions(context)
        except MissingTableError:
            return create_response(200, True, data={"transactions": []})
        return create_response(200, True, data={"transactions": result.data or []})

    if req.method == "POST" and (not action or action == "create"):
        data = _body(req)
        if not isinstance(data, dict):
            return create_response(400, False, error="Request body must be valid JSON.")
        invoice_id = str(data.get("invoice_id") or "").strip()
        bill_id = str(data.get("bill_id") or "").strip()
        if bool(invoice_id) == bool(bill_id):
            return create_response(400, False, error="Exactly one of invoice_id or bill_id is required.")
        amount = _amount(data.get("amount"))
        if amount is None:
            return create_response(400, False, error="A positive payment amount is required.")
        payment_mode = str(data.get("payment_mode") or "").strip().lower()
        if payment_mode not in PAYMENT_MODES:
            return create_response(400, False, error="payment_mode must be one of cash, neft_rtgs_imps, upi, cheque, card, or other.")
        resource_type = "invoice" if invoice_id else "bill"
        resource_id = invoice_id or bill_id
        try:
            parent = repository.get_parent(context, resource_type, resource_id)
        except MissingTableError:
            return create_response(500, False, error="Cashflow payment tables are not configured.")
        if not parent.data:
            return create_response(404, False, error="Payment parent resource not found.")
        if not identity_can_access_record(auth.get("identity") or {}, parent.data[0].get("created_by")):
            return create_response(403, False, error="You can only pay or collect on documents you uploaded.")
        parent_status = str(parent.data[0].get("status") or "").lower()
        if parent_status in {"cancelled", "paid"}:
            return create_response(409, False, error="This document cannot accept another payment.")
        existing = client.table("cashflow_transactions").select("amount").eq("company_id", context.company_id).eq("invoice_id" if invoice_id else "bill_id", resource_id).execute()
        # AR stores net amount and GST separately; AP stores amount as the
        # already-gross bill value, so GST must not be added twice for bills.
        gross = float(parent.data[0].get("amount") or 0)
        if resource_type == "invoice":
            gross += float(parent.data[0].get("gst_amount") or 0)
        already_paid = sum(float(row.get("amount") or 0) for row in (existing.data or []))
        if amount > max(gross - already_paid, 0):
            return create_response(400, False, error="Payment amount cannot exceed the remaining balance due.")
        validation_error = repository.validate_payment(parent, amount, data.get("transaction_date"))
        if validation_error:
            return create_response(400, False, error=validation_error)
        payload = {
            "invoice_id": invoice_id or None,
            "bill_id": bill_id or None,
            "transaction_date": data.get("transaction_date"),
            "amount": amount,
            "payment_mode": payment_mode,
            "reference_no": data.get("reference_no") or "",
        }
        try:
            result = repository.create_transaction(context, payload)
        except MissingTableError:
            return create_response(500, False, error="Cashflow payment tables are not configured.")
        if already_paid + amount >= gross:
            table = "cashflow_invoices" if invoice_id else "cashflow_bills"
            client.table(table).update({"status": "paid"}).eq("company_id", context.company_id).eq("id", resource_id).execute()
        audit.record(
            client,
            context,
            action="cashflow.payments.create",
            resource_type=resource_type,
            resource_id=resource_id,
            details={"amount": amount, "transaction_id": (result.data or [{}])[0].get("id")},
        )
        return create_response(201, True, data={"transaction": (result.data or [None])[0]})

    return create_response(
        404,
        False,
        error=f"Unsupported payments route action '{action}' for method {req.method}",
    )