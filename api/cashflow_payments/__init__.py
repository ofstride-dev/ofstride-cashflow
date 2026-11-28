from datetime import datetime
from uuid import UUID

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


def _rpc_data(result):
    data = getattr(result, "data", None)
    if isinstance(data, list):
        return data[0] if data else None
    return data


def _rpc_failure(exc):
    message = str(exc)
    lowered = message.lower()
    status = 409 if any(token in lowered for token in ("already", "cannot accept", "cancelled", "not found", "exceed")) else 400
    return create_response(status, False, error=message)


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
            return create_response(403, False, error="Only the document creator or workspace finance admins can pay or collect on this document.")
        transaction_date = data.get("transaction_date")
        if transaction_date:
            try:
                datetime.strptime(str(transaction_date)[:10], "%Y-%m-%d")
            except ValueError:
                return create_response(400, False, error="Invalid transaction_date. Use YYYY-MM-DD.")
        try:
            idempotency_key = str(UUID(str(data.get("idempotency_key"))))
        except (TypeError, ValueError, AttributeError):
            return create_response(400, False, error="A valid idempotency_key is required.")
        try:
            result = client.rpc("create_cashflow_payment", {
                "p_company_id": context.company_id,
                "p_actor_id": context.user_id,
                "p_document_type": resource_type,
                "p_document_id": resource_id,
                "p_amount": amount,
                "p_payment_mode": payment_mode,
                "p_reference_no": data.get("reference_no") or "",
                "p_transaction_date": transaction_date or datetime.now().strftime("%Y-%m-%d"),
                "p_idempotency_key": idempotency_key,
            }).execute()
        except Exception as exc:
            return _rpc_failure(exc)
        payment_result = _rpc_data(result)
        if not isinstance(payment_result, dict) or not payment_result.get("transaction"):
            return create_response(500, False, error="The payment service returned an invalid response.")
        audit.record(
            client,
            context,
            action="cashflow.payments.create",
            resource_type=resource_type,
            resource_id=resource_id,
            details={
                "amount": amount,
                "transaction_id": payment_result["transaction"].get("id"),
                "replayed": payment_result.get("replayed", False),
            },
        )
        return create_response(200 if payment_result.get("replayed") else 201, True, data=payment_result)

    if req.method == "POST" and action in {"update", "cancel"}:
        data = _body(req)
        if not isinstance(data, dict):
            return create_response(400, False, error="Request body must be valid JSON.")
        transaction_id = str(data.get("transaction_id") or "").strip()
        reason = str(data.get("reason") or "").strip()
        if not transaction_id or len(reason) < 3:
            return create_response(400, False, error="transaction_id and a correction reason of at least 3 characters are required.")
        try:
            transaction_result = (
                client.table("cashflow_transactions")
                .select("id,company_id,invoice_id,bill_id,created_by")
                .eq("company_id", context.company_id)
                .eq("id", transaction_id)
                .limit(1)
                .execute()
            )
        except Exception as exc:
            return _rpc_failure(exc)
        transactions = transaction_result.data or []
        if not transactions:
            return create_response(404, False, error="Payment not found.")
        transaction = transactions[0]
        if bool(transaction.get("invoice_id")) == bool(transaction.get("bill_id")):
            return create_response(409, False, error="This payment is not linked to an invoice or bill.")
        resource_type = "invoice" if transaction.get("invoice_id") else "bill"
        resource_id = transaction.get("invoice_id") or transaction.get("bill_id")
        try:
            parent = repository.get_parent(context, resource_type, resource_id)
        except MissingTableError:
            return create_response(500, False, error="Cashflow payment tables are not configured.")
        parent_rows = parent.data or []
        if not parent_rows:
            return create_response(404, False, error="Payment parent resource not found.")
        if not identity_can_access_record(auth.get("identity") or {}, parent_rows[0].get("created_by")):
            return create_response(403, False, error="Only the document creator or workspace finance admins can correct this payment.")

        try:
            if action == "cancel":
                result = client.rpc("cancel_cashflow_payment", {
                    "p_company_id": context.company_id,
                    "p_actor_id": context.user_id,
                    "p_transaction_id": transaction_id,
                    "p_reason": reason,
                }).execute()
            else:
                amount = _amount(data.get("amount"))
                payment_mode = str(data.get("payment_mode") or "").strip().lower()
                if amount is None or payment_mode not in PAYMENT_MODES:
                    return create_response(400, False, error="A positive amount and supported payment mode are required.")
                result = client.rpc("update_cashflow_payment", {
                    "p_company_id": context.company_id,
                    "p_actor_id": context.user_id,
                    "p_transaction_id": transaction_id,
                    "p_amount": amount,
                    "p_payment_mode": payment_mode,
                    "p_reference_no": data.get("reference_no") or "",
                    "p_reason": reason,
                }).execute()
        except Exception as exc:
            return _rpc_failure(exc)

        payment_result = _rpc_data(result)
        if not isinstance(payment_result, dict) or not payment_result.get("transaction"):
            return create_response(500, False, error="The payment service returned an invalid response.")
        audit.record(
            client,
            context,
            action=f"cashflow.payments.{action}",
            resource_type=resource_type,
            resource_id=resource_id,
            details={"transaction_id": transaction_id, "reason": reason},
        )
        return create_response(200, True, data=payment_result)

    return create_response(
        404,
        False,
        error=f"Unsupported payments route action '{action}' for method {req.method}",
    )