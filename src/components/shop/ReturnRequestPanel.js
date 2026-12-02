'use client';

import { useState } from 'react';
import {
  canCloseUnreturned,
  canEscalateReturn,
  canWithdrawReturn,
  closeUnreturnedReturn,
  confirmReturnReceived,
  describeReturnStatus,
  escalateReturn,
  markReturnShipped,
  needsItemBack,
  respondReturn,
  sendBackDeadline,
  withdrawReturn,
} from '@/lib/returns';
import Img from '@/components/ui/Img';
import RefundBox from './RefundBox';
import { useDialog } from '@/components/ui/Dialog';

const formatDate = (value) =>
  value ? new Date(value).toLocaleString('en-PH', { dateStyle: 'medium', timeStyle: 'short' }) : '';

const inputClass =
  'w-full rounded-lg border border-gray-300 bg-white px-3 text-sm text-gray-900 focus:outline-none focus:ring-2 focus:ring-blue-500';

/**
 * A return / refund request on an order card, with every step of sending
 * the item back:
 *
 *   customer asks -> shop approves (item back, or refund only) or declines
 *   -> customer sends it back -> shop confirms it arrived (and restocks)
 *   -> refund sent
 *
 * The customer can withdraw, and can ask the admin to review a declined
 * return once. The admin decides disputes and sends refunds for orders paid
 * online.
 *
 * role: 'buyer' | 'seller' | 'admin'
 * defaultReturnAddress: the shop's address, offered when approving a return
 */
export default function ReturnRequestPanel({
  request,
  order,
  role,
  onChanged,
  defaultReturnAddress = '',
  refunds = [],
}) {
  const { showConfirm } = useDialog();
  const [note, setNote] = useState('');
  const [returnItem, setReturnItem] = useState(true);
  const [address, setAddress] = useState(null);
  const [tracking, setTracking] = useState('');
  // A damaged, defective or incomplete item is usually not resold, so restocking
  // starts unticked for those reasons; the shop decides after checking it.
  const [restock, setRestock] = useState(
    () => !/damaged|defective|missing|wrong item/i.test(request?.reason || '')
  );
  const [disputeReason, setDisputeReason] = useState('');
  const [showDispute, setShowDispute] = useState(false);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');

  if (!request) return null;

  const isBuyer = role === 'buyer';
  const isAdmin = role === 'admin';
  const isReturn = request.kind === 'return';
  const itemBack = needsItemBack(request);
  const status = describeReturnStatus(request, role);
  const returnAddress = address ?? defaultReturnAddress ?? '';

  // Who can do what right now. Answering a request and receiving the item
  // back are the shop's steps; the admin only rules on disputes.
  const isSeller = role === 'seller';
  const isOnline = order?.payment_method === 'xendit';
  const canAnswer =
    (isSeller && request.status === 'requested') || (isAdmin && request.status === 'disputed');
  const canConfirmReceived = isSeller && itemBack && ['approved', 'returning'].includes(request.status);
  const refundReady =
    request.status === 'received' ||
    (request.status === 'approved' && (request.kind === 'cancel_refund' || !itemBack));
  // The admin may refund an online order whose parcel got lost on the way
  // back. Cash on Delivery money is with the shop, so only the shop refunds it.
  const adminOverride = isAdmin && isOnline && itemBack && ['approved', 'returning'].includes(request.status);
  // The refund box shows from the start, so the customer sees the amount and
  // can say where a cash-order refund should go while the shop decides.
  const showRefund = ['requested', 'disputed', 'approved', 'returning', 'received', 'refunded'].includes(request.status);

  const run = async (label, action, { confirm } = {}) => {
    if (confirm) {
      const ok = await showConfirm(confirm);
      if (!ok) return;
    }
    setBusy(label);
    setError('');
    try {
      await action();
      setNote('');
      setTracking('');
      setDisputeReason('');
      setShowDispute(false);
      if (onChanged) await onChanged();
    } catch (actionError) {
      setError(actionError.message);
    } finally {
      setBusy('');
    }
  };

  // The steps so far, oldest first
  const timeline = [
    { label: 'Requested', at: request.created_at },
    request.approved_at && {
      label: !isReturn ? 'Approved' : itemBack ? 'Approved: item to be sent back' : 'Approved: refund without return',
      at: request.approved_at,
    },
    request.shipped_back_at && { label: 'Item sent back', at: request.shipped_back_at },
    request.received_at && {
      label: request.restocked ? 'Shop received it (put back in stock)' : 'Shop received it',
      at: request.received_at,
    },
    request.disputed_at && { label: 'Sent to the admin for review', at: request.disputed_at },
    ['declined', 'withdrawn', 'refunded'].includes(request.status) &&
      request.resolved_at && {
        label: { declined: 'Declined', withdrawn: 'Withdrawn', refunded: 'Refunded' }[request.status],
        at: request.resolved_at,
      },
  ].filter(Boolean);

  const deadline = sendBackDeadline(request);

  return (
    <div className={`mt-3 rounded-lg border p-3 text-sm ${status.tone}`}>
      <p className="font-semibold">
        {isReturn ? 'Return / refund request' : 'Cancel & refund request'} · {status.label}
      </p>
      <p className="mt-1">
        <span className="font-medium">Reason:</span> {request.reason}
      </p>
      {request.details && <p className="mt-1 whitespace-pre-line">{request.details}</p>}
      {Array.isArray(request.photos) && request.photos.length > 0 && (
        <div className="mt-2 flex flex-wrap gap-2">
          {request.photos.map((url) => (
            <a key={url} href={url} target="_blank" rel="noopener noreferrer">
              <Img src={url} alt="Photo from the customer" width={128} className="h-14 w-14 rounded-lg border border-white object-cover" />
            </a>
          ))}
        </div>
      )}

      {timeline.length > 1 && (
        <ol className="mt-3 space-y-1 border-l-2 border-black/10 pl-3 text-xs">
          {timeline.map((step) => (
            <li key={step.label}>
              <span className="font-medium">{step.label}</span>
              <span className="opacity-70"> · {formatDate(step.at)}</span>
            </li>
          ))}
        </ol>
      )}

      {request.response_note && (
        <p className="mt-2">
          <span className="font-medium">{isBuyer ? "Shop's note" : role === 'seller' ? 'Your note' : "Shop's note"}:</span>{' '}
          {request.response_note}
        </p>
      )}
      {request.dispute_reason && (
        <p className="mt-2">
          <span className="font-medium">{isBuyer ? 'What you told the admin' : "Customer's reason for review"}:</span>{' '}
          {request.dispute_reason}
        </p>
      )}
      {request.admin_note && (
        <p className="mt-2">
          <span className="font-medium">Admin&apos;s decision:</span> {request.admin_note}
        </p>
      )}

      {/* Where the item goes back, and how it is getting there */}
      {itemBack && request.return_address && ['approved', 'returning', 'received'].includes(request.status) && (
        <div className="mt-3 rounded-lg bg-white/70 p-3 text-gray-900">
          <p className="text-xs font-semibold uppercase tracking-wide text-gray-500">
            {isBuyer ? 'Send the item back to' : 'Return address'}
          </p>
          <p className="mt-1 whitespace-pre-line font-medium">{request.return_address}</p>
          {request.status === 'approved' && deadline && (
            <p className="mt-1 text-xs text-gray-600">
              {isBuyer ? 'Please send it by ' : 'The customer has until '}
              <strong>{deadline.toLocaleDateString('en-PH', { dateStyle: 'medium' })}</strong>
              {isBuyer ? '. Pack it with all its parts and tags.' : ' to send it.'}
            </p>
          )}
          {request.return_tracking && (
            <p className="mt-2 text-xs">
              <span className="font-semibold">Tracking / note:</span> {request.return_tracking}
            </p>
          )}
        </div>
      )}

      {/* ---------------- Customer ---------------- */}
      {isBuyer && request.status === 'approved' && itemBack && (
        <div className="mt-3 space-y-2">
          <input
            value={tracking}
            onChange={(event) => setTracking(event.target.value.slice(0, 300))}
            placeholder="Courier and tracking number, or how you returned it (optional)"
            aria-label="Courier and tracking number"
            className={`${inputClass} min-h-[44px]`}
          />
          <button
            type="button"
            disabled={Boolean(busy)}
            onClick={() => run('shipped', () => markReturnShipped(request.id, tracking))}
            className="min-h-[44px] rounded-lg bg-blue-600 px-4 font-semibold text-white hover:bg-blue-700 disabled:opacity-50"
          >
            {busy === 'shipped' ? 'Saving…' : 'I sent it back'}
          </button>
        </div>
      )}
      {isBuyer && request.status === 'approved' && !itemBack && (
        <p className="mt-2 text-xs">
          {isReturn ? 'You do not need to send the item back. ' : ''}You will be notified when your money has been sent
          back.
        </p>
      )}
      {isBuyer && request.status === 'returning' && (
        <p className="mt-2 text-xs">The shop will confirm when the item arrives, then your refund is sent.</p>
      )}
      {isBuyer && request.status === 'received' && (
        <p className="mt-2 text-xs">You will be notified when your money has been sent back.</p>
      )}
      {isBuyer && request.status === 'declined' && (
        <p className="mt-2">
          {isReturn
            ? 'Your return request was declined, so no refund will be made for this order.'
            : 'The shop declined your request to cancel and refund this order, so the order goes ahead and no refund will be made.'}{' '}
          Message the shop if you have questions.
        </p>
      )}
      {isBuyer && canEscalateReturn(request) && (
        <div className="mt-3">
          {!showDispute ? (
            <button
              type="button"
              onClick={() => setShowDispute(true)}
              className="min-h-[44px] rounded-lg border border-purple-300 bg-white px-4 font-semibold text-purple-700 hover:bg-purple-50"
            >
              Ask CONNECT-Daet to review
            </button>
          ) : (
            <div className="space-y-2">
              <textarea
                value={disputeReason}
                onChange={(event) => setDisputeReason(event.target.value.slice(0, 1000))}
                rows={3}
                placeholder="Why do you disagree with the shop's decision?"
                aria-label="Why you disagree"
                className={`${inputClass} p-3`}
              />
              <div className="flex flex-wrap gap-2">
                <button
                  type="button"
                  disabled={Boolean(busy) || !disputeReason.trim()}
                  onClick={() => run('dispute', () => escalateReturn(request.id, disputeReason))}
                  className="min-h-[44px] rounded-lg bg-purple-600 px-4 font-semibold text-white hover:bg-purple-700 disabled:opacity-50"
                >
                  {busy === 'dispute' ? 'Sending…' : 'Send to the admin'}
                </button>
                <button
                  type="button"
                  onClick={() => setShowDispute(false)}
                  className="min-h-[44px] rounded-lg bg-white px-4 font-semibold text-gray-700 hover:bg-gray-100"
                >
                  Back
                </button>
              </div>
              <p className="text-xs">The admin reviews it once, and their decision is final.</p>
            </div>
          )}
        </div>
      )}
      {isBuyer && canWithdrawReturn(request) && (
        <button
          type="button"
          disabled={Boolean(busy)}
          onClick={() =>
            run('withdraw', () => withdrawReturn(request.id), {
              confirm: {
                title: 'Withdraw this request?',
                message: isReturn
                  ? 'The shop stops processing your return and no refund is made. You can ask again while the return window is open.'
                  : 'Your order goes ahead as normal and no refund is made.',
                confirmLabel: 'Withdraw request',
              },
            })
          }
          className="mt-3 block min-h-[40px] text-xs font-semibold text-gray-600 underline hover:text-gray-900 disabled:opacity-50"
        >
          {busy === 'withdraw' ? 'Withdrawing…' : 'Withdraw this request'}
        </button>
      )}

      {/* ---------------- Shop / admin: answer ---------------- */}
      {canAnswer && (
        <div className="mt-3 space-y-3 rounded-lg bg-white/70 p-3 text-gray-900">
          {request.status === 'disputed' && (
            <p className="text-xs font-medium text-purple-800">
              The shop declined this and the customer asked you to review it. Your decision is final.
            </p>
          )}
          {isReturn && (
            <fieldset className="space-y-2">
              <legend className="mb-1 text-xs font-semibold uppercase tracking-wide text-gray-500">If you approve</legend>
              <label className="flex cursor-pointer items-start gap-2">
                <input
                  type="radio"
                  name={`return-mode-${request.id}`}
                  checked={returnItem}
                  onChange={() => setReturnItem(true)}
                  className="mt-0.5 h-4 w-4"
                />
                <span>
                  <span className="font-medium">Customer sends the item back first</span>
                  <span className="block text-xs text-gray-500">Refund after it arrives; you can put it back in stock.</span>
                </span>
              </label>
              <label className="flex cursor-pointer items-start gap-2">
                <input
                  type="radio"
                  name={`return-mode-${request.id}`}
                  checked={!returnItem}
                  onChange={() => setReturnItem(false)}
                  className="mt-0.5 h-4 w-4"
                />
                <span>
                  <span className="font-medium">Refund without a return</span>
                  <span className="block text-xs text-gray-500">The customer keeps the item (e.g. it cannot be resold).</span>
                </span>
              </label>
              {returnItem && (
                <label className="block text-xs font-semibold text-gray-700">
                  Return address
                  <textarea
                    value={returnAddress}
                    onChange={(event) => setAddress(event.target.value.slice(0, 300))}
                    rows={2}
                    placeholder={isAdmin ? "Leave blank to use the shop's address" : 'Where the customer sends the item'}
                    className={`${inputClass} mt-1 p-2 font-normal`}
                  />
                </label>
              )}
            </fieldset>
          )}
          <input
            value={note}
            onChange={(event) => setNote(event.target.value.slice(0, 500))}
            placeholder="Note to the customer (required to decline)"
            aria-label="Note to the customer"
            className={`${inputClass} min-h-[40px]`}
          />
          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              disabled={Boolean(busy) || (isReturn && returnItem && !returnAddress.trim() && !isAdmin)}
              onClick={() =>
                run('approve', () =>
                  respondReturn(request.id, true, note, { kind: request.kind, returnItem, returnAddress })
                )
              }
              className="min-h-[40px] rounded-lg bg-green-600 px-4 font-semibold text-white hover:bg-green-700 disabled:opacity-50"
            >
              {busy === 'approve' ? 'Approving…' : 'Approve'}
            </button>
            <button
              type="button"
              disabled={Boolean(busy) || !note.trim()}
              onClick={() => run('decline', () => respondReturn(request.id, false, note, { kind: request.kind }))}
              className="min-h-[40px] rounded-lg border border-red-300 bg-white px-4 font-semibold text-red-600 hover:bg-red-50 disabled:opacity-50"
            >
              {busy === 'decline' ? 'Declining…' : 'Decline'}
            </button>
          </div>
          {isReturn && returnItem && !returnAddress.trim() && !isAdmin && (
            <p className="text-xs text-amber-800">Type the return address to approve.</p>
          )}
          {request.kind === 'cancel_refund' && (
            <p className="text-xs">Approving cancels the order: stock and reward points go back automatically.</p>
          )}
        </div>
      )}

      {isAdmin && request.status === 'requested' && (
        <p className="mt-2 text-xs">The shop answers this request. You step in only if the customer asks you to review a decline.</p>
      )}
      {isAdmin && itemBack && ['approved', 'returning'].includes(request.status) && (
        <p className="mt-2 text-xs">The shop confirms here once the item arrives back.</p>
      )}

      {role === 'seller' && request.status === 'disputed' && (
        <p className="mt-2 text-xs">The CONNECT-Daet admin is reviewing this. You will be notified of the decision.</p>
      )}

      {/* ---------------- Shop / admin: the item arrives ---------------- */}
      {canConfirmReceived && (
        <div className="mt-3 space-y-2 rounded-lg bg-white/70 p-3 text-gray-900">
          <p className="text-xs">
            {request.status === 'returning'
              ? 'The customer says the item is on its way. Confirm once it has arrived and you have checked it.'
              : 'Waiting for the customer to send the item back. If it has already arrived, you can confirm it now.'}
          </p>
          <label className="flex cursor-pointer items-center gap-2 text-sm">
            <input type="checkbox" checked={restock} onChange={(event) => setRestock(event.target.checked)} className="h-4 w-4" />
            Put the item{order?.my_items?.length > 1 || order?.shop_order_items?.length > 1 ? 's' : ''} back in stock
          </label>
          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              disabled={Boolean(busy)}
              onClick={() => run('received', () => confirmReturnReceived(request.id, restock))}
              className="min-h-[40px] rounded-lg bg-blue-600 px-4 font-semibold text-white hover:bg-blue-700 disabled:opacity-50"
            >
              {busy === 'received' ? 'Saving…' : 'I received the item'}
            </button>
            {canCloseUnreturned(request) && (
              <button
                type="button"
                disabled={Boolean(busy)}
                onClick={() =>
                  run('close', () => closeUnreturnedReturn(request.id), {
                    confirm: {
                      title: 'Close this return?',
                      message: 'The customer did not send the item back within 7 days, so no refund is made.',
                      confirmLabel: 'Close return',
                    },
                  })
                }
                className="min-h-[40px] rounded-lg border border-gray-300 bg-white px-4 font-semibold text-gray-700 hover:bg-gray-50 disabled:opacity-50"
              >
                {busy === 'close' ? 'Closing…' : 'Close: not sent back'}
              </button>
            )}
          </div>
        </div>
      )}

      {/* ---------------- The refund ---------------- */}
      {showRefund && (
        <>
          {adminOverride && (
            <p className="mt-3 text-xs text-purple-900">
              The shop has not confirmed receiving the item. Refund now only if the parcel was lost or the shop agrees.
            </p>
          )}
          <RefundBox
            order={order}
            request={request}
            refunds={refunds}
            role={role}
            ready={refundReady || adminOverride}
            onChanged={onChanged}
          />
        </>
      )}

      {error && (
        <p className="mt-2 text-xs text-red-700" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}
