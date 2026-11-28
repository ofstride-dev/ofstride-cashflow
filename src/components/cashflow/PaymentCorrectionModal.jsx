import { useState } from "react";

export default function PaymentCorrectionModal({ payment, onClose, onConfirm }) {
  const [amount, setAmount] = useState(String(payment?.amount ?? ""));
  const [paymentMode, setPaymentMode] = useState(payment?.payment_mode || "cash");
  const [referenceNo, setReferenceNo] = useState(payment?.reference_no || "");
  const [reason, setReason] = useState("");
  const [processing, setProcessing] = useState(false);
  const [resultMessage, setResultMessage] = useState(null);
  const isCancel = payment?.action === "cancel";

  const submit = async (event) => {
    event.preventDefault();
    if (!reason.trim() || processing || resultMessage?.type === "success") return;
    setProcessing(true);
    setResultMessage({ type: "processing", text: isCancel ? "Cancelling payment… Please wait." : "Saving payment correction… Please wait." });
    try {
      await onConfirm({
        action: payment.action,
        transactionId: payment.id,
        amount: Number(amount),
        paymentMode,
        referenceNo: referenceNo.trim(),
        reason: reason.trim(),
      });
      setResultMessage({
        type: "success",
        text: isCancel ? "Payment cancelled. The change is recorded for audit." : "Payment correction saved. The change is recorded for audit.",
      });
    } catch (error) {
      setResultMessage({
        type: "error",
        text: error instanceof Error ? error.message : "The payment correction could not be saved.",
      });
    } finally {
      setProcessing(false);
    }
  };

  if (!payment) return null;

  return (
    <div className="fixed inset-0 z-[85] flex items-center justify-center bg-slate-950/50 px-4 py-6" role="presentation">
      <div className="w-full max-w-md rounded-2xl bg-white p-6 shadow-2xl" role="dialog" aria-modal="true" aria-labelledby="payment-correction-title">
        <h2 id="payment-correction-title" className="text-xl font-semibold text-primary">
          {isCancel ? "Cancel payment" : "Edit payment"}
        </h2>
        <p className="mt-2 text-sm text-muted">
          Original amount: <strong className="text-primary">₹{Number(payment.amount).toFixed(2)}</strong>
        </p>
        <form onSubmit={submit} className="mt-5 space-y-4">
          {!isCancel && (
            <>
              <div>
                <label htmlFor="correct-payment-amount" className="mb-1 block text-sm font-medium text-primary">Correct amount (₹)</label>
                <input
                  id="correct-payment-amount"
                  type="number"
                  min="0.01"
                  step="0.01"
                  required
                  value={amount}
                  onChange={(event) => setAmount(event.target.value)}
                  disabled={processing || resultMessage?.type === "success"}
                  className="input-ui w-full"
                />
              </div>
              <div>
                <label htmlFor="correct-payment-mode" className="mb-1 block text-sm font-medium text-primary">Mode of payment</label>
                <select id="correct-payment-mode" value={paymentMode} onChange={(event) => setPaymentMode(event.target.value)} disabled={processing || resultMessage?.type === "success"} className="input-ui w-full">
                  <option value="cash">Cash</option>
                  <option value="neft_rtgs_imps">NEFT / RTGS / IMPS</option>
                  <option value="upi">UPI</option>
                  <option value="cheque">Cheque</option>
                  <option value="card">Card</option>
                  <option value="other">Other</option>
                </select>
              </div>
              <div>
                <label htmlFor="correct-payment-reference" className="mb-1 block text-sm font-medium text-primary">Reference</label>
                <input id="correct-payment-reference" value={referenceNo} onChange={(event) => setReferenceNo(event.target.value)} disabled={processing || resultMessage?.type === "success"} className="input-ui w-full" />
              </div>
            </>
          )}
          <div>
            <label htmlFor="payment-correction-reason" className="mb-1 block text-sm font-medium text-primary">Reason (required)</label>
            <textarea
              id="payment-correction-reason"
              required
              minLength={3}
              rows={3}
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              disabled={processing || resultMessage?.type === "success"}
              className="input-ui w-full"
              placeholder="Explain why this payment is being corrected"
            />
          </div>
          {resultMessage && (
            <div
              className={`rounded-xl border px-4 py-4 text-base font-semibold ${
                resultMessage.type === "success"
                  ? "border-emerald-300 bg-emerald-50 text-emerald-900"
                  : resultMessage.type === "error"
                    ? "border-red-300 bg-red-50 text-red-900"
                    : "border-blue-300 bg-blue-50 text-blue-900"
              }`}
              role={resultMessage.type === "error" ? "alert" : "status"}
              aria-live="polite"
            >
              {resultMessage.text}
            </div>
          )}
          <div className="flex justify-end gap-3">
            {resultMessage?.type === "success" ? (
              <button type="button" onClick={onClose} className="btn-ui btn-ui-primary">Done</button>
            ) : (
              <>
                <button type="button" onClick={onClose} disabled={processing} className="btn-ui btn-ui-neutral">Close</button>
                <button type="submit" disabled={processing || !reason.trim() || (!isCancel && (!Number.isFinite(Number(amount)) || Number(amount) <= 0))} className={`btn-ui ${isCancel ? "btn-ui-danger" : "btn-ui-primary"}`}>
                  {processing ? "Processing…" : isCancel ? "Cancel payment" : "Save correction"}
                </button>
              </>
            )}
          </div>
        </form>
      </div>
    </div>
  );
}
