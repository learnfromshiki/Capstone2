'use client';

import { useState } from 'react';
import {
  REFUND_METHOD_LABEL,
  markOrderRefunded,
  refundAmountFor,
  sendXenditRefund,
  setRefundDestination,
} from '@/lib/returns';
import { formatPeso } from '@/lib/orders';
import { useDialog } from '@/components/ui/Dialog';

const formatDate = (value) =>
  value ? new Date(value).toLocaleString('en-PH', { dateStyle: 'medium', timeStyle: 'short' }) : '';

const inputClass =
  'min-h-[44px] w-full rounded-lg border border-gray-300 bg-white px-3 text-sm text-gray-900 focus:outline-none focus:ring-2 focus:ring-blue-500';

/**
 * The refund for one order: how much, where it goes, and where it stands.
 *
 * Customer: sees the amount and destination, chooses where a cash-order
 * refund goes, and sees the reference once it is sent.
 * Shop: sends a Cash on Delivery refund itself (it holds that money) and
 * records it with its transfer reference.
 * Admin: sends an online refund through Xendit (or records one sent from the
 * Xendit dashboard). Admin only watches cash-order refunds.
 *
 * `ready` is true when the order is due its refund now (return received,
 * refund-only approved, cancel & refund approved, or paid then cancelled).
 */
export default function RefundBox({ order, request, refunds = [], role, ready, onChanged }) {
  const { showConfirm } = useDialog();
  const [method, setMethod] = useState(request?.refund_method && request.refund_method !== 'original' ? request.refund_method : 'gcash');
  const [accountName, setAccountName] = useState(request?.refund_account_name || '');
  const [accountNumber, setAccountNumber] = useState(request?.refund_account_number || '');
  const [bankName, setBankName] = useState('');
  const [editingDestination, setEditingDestination] = useState(false);
  const [reference, setReference] = useState('');
  const [note, setNote] = useState('');
  const [manualOnline, setManualOnline] = useState(false);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const [info, setInfo] = useState('');

  if (!order) return null;

  const isBuyer = role === 'buyer';
  const isAdmin = role === 'admin';
  const isOnline = order.payment_method === 'xendit';
  const amount = refundAmountFor(order);
  const latest = refunds[0] || null;
  const done = order.payment_status === 'refunded' || latest?.status === 'succeeded';
  const processing = latest?.status === 'pending';
  const destinationSet = isOnline || ['gcash', 'bank', 'cash'].includes(request?.refund_method);
  const closed = request && ['declined', 'withdrawn'].includes(request.status);
  if (closed && !done) return null;

  const destinationText = isOnline
    ? `Back to the online payment method ${isBuyer ? 'you' : 'the customer'} used (GCash, Maya, card…)`
    : request?.refund_method === 'gcash'
    ? `GCash ${request.refund_account_number} · ${request.refund_account_name}`
    : request?.refund_method === 'bank'
    ? `${request.refund_account_name} · ${request.refund_account_number}`
    : request?.refund_method === 'cash'
    ? 'Cash, collected at the shop'
    : null;

  const run = async (label, action, confirm) => {
    if (confirm && !(await showConfirm(confirm))) return;
    setBusy(label);
    setError('');
    setInfo('');
    try {
      const result = await action();
      if (result?.status === 'pending') {
        setInfo('Xendit is processing the refund. The order is marked refunded as soon as Xendit confirms it.');
      }
      setReference('');
      setNote('');
      setEditingDestination(false);
      if (onChanged) await onChanged();
    } catch (actionError) {
      setError(actionError.message);
    } finally {
      setBusy('');
    }
  };

  const saveDestination = () =>
    run('destination', () =>
      setRefundDestination(request.id, {
        method,
        accountName: method === 'bank' ? [bankName.trim(), accountName.trim()].filter(Boolean).join(' · ') : accountName,
        accountNumber,
      })
    );

  const pointsNote =
    Number(order.points_redeemed) > 0
      ? ` The ${Number(order.points_redeemed).toLocaleString()} reward points you used are given back as points.`
      : '';

  // ---------- what everyone sees ----------
  return (
    <div className="mt-3 rounded-lg border border-gray-200 bg-white p-3 text-sm text-gray-900">
      <div className="flex flex-wrap items-baseline justify-between gap-2">
        <p className="font-semibold">Refund</p>
        <p className="text-lg font-bold text-blue-700">₱{formatPeso(amount)}</p>
      </div>
      <p className="text-xs text-gray-500">
        {isBuyer ? 'What you paid for this order' : 'What the customer paid for this order'}
        {Number(order.voucher_discount) > 0 || Number(order.points_discount) > 0 ? ', after discounts' : ''}.
        {isBuyer ? pointsNote : ''}
      </p>

      {/* Status */}
      {done ? (
        <div className="mt-2 rounded-lg bg-green-50 p-2 text-green-900">
          <p className="font-semibold">✓ Refunded{latest?.completed_at ? ` · ${formatDate(latest.completed_at)}` : ''}</p>
          {latest && (
            <p className="mt-0.5 text-xs">
              {REFUND_METHOD_LABEL[latest.method] || latest.method}
              {latest.destination && latest.method !== 'xendit' ? ` · ${latest.destination}` : ''}
              {latest.provider_refund_id || latest.reference
                ? ` · Ref: ${latest.provider_refund_id || latest.reference}`
                : ''}
            </p>
          )}
          {isBuyer && latest?.method === 'xendit' && (
            <p className="mt-1 text-xs">Online refunds can take a few days to show, depending on your bank or e-wallet.</p>
          )}
        </div>
      ) : processing ? (
        <p className="mt-2 rounded-lg bg-blue-50 p-2 text-xs text-blue-900">
          Refund processing with Xendit since {formatDate(latest.created_at)}. It is marked refunded once Xendit confirms it.
        </p>
      ) : ready ? (
        <p className="mt-2 rounded-lg bg-amber-50 p-2 text-xs text-amber-900">
          {isBuyer
            ? isOnline
              ? 'Your refund is being prepared by CONNECT-Daet.'
              : destinationSet
              ? 'Your refund is being prepared by the shop.'
              : 'Choose below where you want to receive your refund.'
            : isOnline && !isAdmin
            ? 'Paid online: the CONNECT-Daet admin sends this refund.'
            : !isOnline && isAdmin
            ? 'Cash on Delivery: the shop collected this money, so the shop sends the refund to the customer and records it here.'
            : 'Ready to refund.'}
        </p>
      ) : (
        <p className="mt-2 text-xs text-gray-500">
          {request?.kind === 'return' && request?.return_item
            ? 'The refund is sent after the shop receives the returned item.'
            : 'The refund is sent once the request is approved.'}
        </p>
      )}
      {latest?.status === 'failed' && !done && !isBuyer && (
        <p className="mt-2 rounded-lg bg-red-50 p-2 text-xs text-red-800">
          Last attempt failed ({formatDate(latest.updated_at)}): {latest.failure_reason || 'no reason given'}.
        </p>
      )}

      {!done && destinationText && (
        <p className="mt-2 text-xs">
          <span className="font-semibold">Refund to:</span> {destinationText}
        </p>
      )}

      {/* ---------- customer: where should the money go (cash orders) ---------- */}
      {isBuyer && !isOnline && request && !done && !processing && (!destinationSet || editingDestination) && (
        <div className="mt-3 space-y-2">
          <p className="text-xs font-semibold uppercase tracking-wide text-gray-500">Where should we send your refund?</p>
          <div className="flex flex-wrap gap-2" role="radiogroup" aria-label="Refund method">
            {[
              ['gcash', 'GCash'],
              ['bank', 'Bank transfer'],
              ['cash', 'Cash at the shop'],
            ].map(([value, label]) => (
              <button
                key={value}
                type="button"
                role="radio"
                aria-checked={method === value}
                onClick={() => setMethod(value)}
                className={`min-h-[40px] rounded-lg border-2 px-3 text-sm font-medium ${
                  method === value ? 'border-blue-600 bg-blue-50 text-blue-700' : 'border-gray-200 text-gray-700'
                }`}
              >
                {label}
              </button>
            ))}
          </div>
          {method === 'gcash' && (
            <>
              <input value={accountName} onChange={(e) => setAccountName(e.target.value.slice(0, 120))} placeholder="Name on the GCash account" aria-label="Name on the GCash account" className={inputClass} />
              <input value={accountNumber} onChange={(e) => setAccountNumber(e.target.value.replace(/[^\d]/g, '').slice(0, 11))} placeholder="GCash number, e.g. 09171234567" inputMode="numeric" aria-label="GCash number" className={inputClass} />
            </>
          )}
          {method === 'bank' && (
            <>
              <input value={bankName} onChange={(e) => setBankName(e.target.value.slice(0, 40))} placeholder="Bank, e.g. BDO" aria-label="Bank" className={inputClass} />
              <input value={accountName} onChange={(e) => setAccountName(e.target.value.slice(0, 80))} placeholder="Account name" aria-label="Account name" className={inputClass} />
              <input value={accountNumber} onChange={(e) => setAccountNumber(e.target.value.slice(0, 40))} placeholder="Account number" aria-label="Account number" className={inputClass} />
            </>
          )}
          {method === 'cash' && <p className="text-xs text-gray-600">The shop gives the money back when you visit. Message the shop to agree on a time.</p>}
          <button
            type="button"
            disabled={Boolean(busy)}
            onClick={saveDestination}
            className="min-h-[44px] rounded-lg bg-blue-600 px-4 font-semibold text-white hover:bg-blue-700 disabled:opacity-50"
          >
            {busy === 'destination' ? 'Saving…' : 'Save refund details'}
          </button>
        </div>
      )}
      {isBuyer && !isOnline && request && destinationSet && !editingDestination && !done && !processing && (
        <button type="button" onClick={() => setEditingDestination(true)} className="mt-1 text-xs font-semibold text-blue-700 underline">
          Change refund details
        </button>
      )}

      {/* ---------- admin: online refund through Xendit ---------- */}
      {isAdmin && isOnline && ready && !done && !processing && (
        <div className="mt-3 space-y-2">
          <button
            type="button"
            disabled={Boolean(busy)}
            onClick={() =>
              run('xendit', () => sendXenditRefund(order.id), {
                title: `Refund ₱${formatPeso(amount)} through Xendit?`,
                message: 'The money goes back to the customer’s original online payment. This cannot be undone.',
                confirmLabel: 'Send refund',
              })
            }
            className="min-h-[44px] rounded-lg bg-blue-600 px-4 font-semibold text-white hover:bg-blue-700 disabled:opacity-50"
          >
            {busy === 'xendit' ? 'Sending…' : `Refund ₱${formatPeso(amount)} via Xendit`}
          </button>
          <button type="button" onClick={() => setManualOnline((value) => !value)} className="block text-xs font-semibold text-gray-600 underline">
            {manualOnline ? 'Hide' : 'Already refunded in the Xendit dashboard? Record it'}
          </button>
        </div>
      )}

      {/* ---------- record a refund made by hand ---------- */}
      {!isBuyer &&
        ready &&
        !done &&
        !processing &&
        ((!isOnline && role === 'seller') || (isOnline && isAdmin && manualOnline)) && (
          <div className="mt-3 space-y-2">
            {!isOnline && !destinationSet ? (
              <p className="text-xs text-amber-800">Waiting for the customer to say where to receive the refund.</p>
            ) : (
              <>
                {(isOnline || request?.refund_method !== 'cash') && (
                  <input
                    value={reference}
                    onChange={(e) => setReference(e.target.value.slice(0, 120))}
                    placeholder={isOnline ? 'Xendit refund ID (rfd-…)' : 'Transfer reference number'}
                    aria-label="Refund reference"
                    className={inputClass}
                  />
                )}
                <input value={note} onChange={(e) => setNote(e.target.value.slice(0, 500))} placeholder="Note to the customer (optional)" aria-label="Note to the customer" className={inputClass} />
                <button
                  type="button"
                  disabled={Boolean(busy) || ((isOnline || request?.refund_method !== 'cash') && !reference.trim())}
                  onClick={() =>
                    run('manual', () => markOrderRefunded(order.id, note, reference), {
                      title: 'Mark this order as refunded?',
                      message: `Only do this after ₱${formatPeso(amount)} has actually been sent to the customer. The customer is notified and the shop's earning for this order is cancelled.`,
                      confirmLabel: 'Mark as refunded',
                    })
                  }
                  className="min-h-[44px] rounded-lg bg-blue-600 px-4 font-semibold text-white hover:bg-blue-700 disabled:opacity-50"
                >
                  {busy === 'manual' ? 'Saving…' : `I sent ₱${formatPeso(amount)} — mark as refunded`}
                </button>
              </>
            )}
          </div>
        )}

      {info && <p className="mt-2 text-xs text-blue-800">{info}</p>}
      {error && (
        <p className="mt-2 text-xs text-red-700" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}
