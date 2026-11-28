import { useRef, useState } from "react";

function createIdempotencyKey() {
  if (globalThis.crypto?.randomUUID) return globalThis.crypto.randomUUID();
  const bytes = globalThis.crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

export default function CollectAmountModal({
  open,
  onClose,
  onConfirm,
  documentLabel = "Invoice",
  documentNumber,
  grossAmount,
  remainingBalance,
  title = "Collect Payment",
  paymentAction = "Collect",
}) {
  const [value, setValue] = useState("");
  const [paymentMode, setPaymentMode] = useState("cash");
  const [referenceNo, setReferenceNo] = useState("");
  const [processing, setProcessing] = useState(false);
  const [resultMessage, setResultMessage] = useState(null);
  const submissionLock = useRef(false);
  const [idempotencyKey] = useState(createIdempotencyKey);

  if (!open) return null;

  const remaining = Number(remainingBalance);
  const amount = Number(value);
  const error = !value
    ? "Enter an amount to continue."
    : !Number.isFinite(amount) || amount <= 0
      ? "Amount must be greater than 0."
      : amount > remaining
        ? `Amount cannot exceed the remaining balance of ₹${remaining.toFixed(2)}.`
        : "";

  const submit = (event) => {
    event.preventDefault();
    if (error || submissionLock.current || resultMessage?.type === "success") return;
    submissionLock.current = true;
    setProcessing(true);
    setResultMessage({ type: "processing", text: "Processing payment… Please wait and do not submit again." });
    Promise.resolve(onConfirm(amount, paymentMode, referenceNo.trim(), idempotencyKey))
      .then(() => setResultMessage({ type: "success", text: "Payment recorded successfully." }))
      .catch((submitError) => {
        submissionLock.current = false;
        setResultMessage({
          type: "error",
          text: submitError instanceof Error ? submitError.message : "Payment could not be recorded. Please try again.",
        });
      })
      .finally(() => setProcessing(false));
  };

  return (
    <div className="fixed inset-0 z-[80] flex items-center justify-center bg-slate-950/50 px-4 py-6" role="presentation">
      <div className="w-full max-w-md rounded-2xl bg-white p-6 shadow-2xl" role="dialog" aria-modal="true" aria-labelledby="collect-modal-title">
        <h2 id="collect-modal-title" className="text-xl font-semibold text-primary">{title}</h2>
        <p className="mt-2 text-sm text-muted">
          {documentLabel} <strong className="text-primary">{documentNumber || "—"}</strong> · Gross amount due <strong className="text-primary">₹{Number(grossAmount).toFixed(2)}</strong>
        </p>
        <p className="mt-1 text-sm text-muted">Remaining balance: ₹{remaining.toFixed(2)}</p>
        <form onSubmit={submit} className="mt-5 space-y-4">
          <div>
            <label htmlFor="collect-amount" className="mb-1 block text-sm font-medium text-primary">Amount to {paymentAction}</label>
            <input
              id="collect-amount"
              type="number"
              inputMode="decimal"
              min="0.01"
              max={remaining}
              step="0.01"
              value={value}
              onChange={(event) => setValue(event.target.value.replace(/[^0-9.]/g, "").replace(/(\..*)\./g, "$1"))}
              className="input-ui w-full"
              autoFocus
              disabled={processing || resultMessage?.type === "success"}
              aria-invalid={Boolean(error)}
              aria-describedby="collect-amount-error"
            />
            <p id="collect-amount-error" className="mt-1 min-h-5 text-sm text-red-700" role="alert">{error}</p>
          </div>
          <div>
            <label htmlFor="collect-payment-mode" className="mb-1 block text-sm font-medium text-primary">Mode of payment</label>
            <select id="collect-payment-mode" value={paymentMode} onChange={(event) => setPaymentMode(event.target.value)} className="input-ui w-full" disabled={processing || resultMessage?.type === "success"}>
              <option value="cash">Cash</option>
              <option value="neft_rtgs_imps">NEFT / RTGS / IMPS</option>
              <option value="upi">UPI</option>
              <option value="cheque">Cheque</option>
              <option value="card">Card</option>
              <option value="other">Other</option>
            </select>
          </div>
          <div>
            <label htmlFor="collect-reference" className="mb-1 block text-sm font-medium text-primary">Reference (optional)</label>
            <input id="collect-reference" value={referenceNo} onChange={(event) => setReferenceNo(event.target.value)} className="input-ui w-full" placeholder="UTR, cheque number, or note" disabled={processing || resultMessage?.type === "success"} />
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
                <button type="button" onClick={onClose} disabled={processing} className="btn-ui btn-ui-neutral">Cancel</button>
                <button type="submit" disabled={Boolean(error) || processing} className="btn-ui btn-ui-primary">
                  {processing ? "Processing…" : paymentAction}
                </button>
              </>
            )}
          </div>
        </form>
      </div>
    </div>
  );
}