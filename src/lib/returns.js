'use client';

import { supabase } from './supabaseClient';
import { requestBadgeRefresh } from './badges';

/**
 * Returns, refunds and review replies (supabase-returns-reviews.sql, plus
 * supabase-return-shipping.sql for sending the item back). The database
 * functions decide who may do what; these only call them and turn a missing
 * setup into a readable message.
 *
 * A return goes:
 *   requested -> approved -> returning (customer sent it back)
 *             -> received (shop has it, may restock) -> refunded
 * or, when the shop refunds without needing the item back:
 *   requested -> approved (return_item = false) -> refunded
 * A declined return can be sent to the admin once (disputed), and the
 * customer can withdraw a request until the item is on its way back.
 */

const NOT_SET_UP = 'This is not set up yet. Ask the admin to run supabase-returns-reviews.sql in Supabase.';
const SHIPPING_NOT_SET_UP =
  'Sending items back is not set up yet. Ask the admin to run supabase-return-shipping.sql in Supabase.';

const isMissing = (error) =>
  /function .* does not exist|could not find the function|relation .* does not exist|schema cache/i.test(
    error?.message || ''
  );

const call = async (fn, args, missingMessage = NOT_SET_UP) => {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw new Error(isMissing(error) ? missingMessage : error.message || 'Something went wrong.');
  requestBadgeRefresh();
  return data;
};

export const RETURN_REASONS = [
  'Item arrived damaged',
  'Wrong item or wrong option sent',
  'Item is missing parts or quantity',
  'Item is different from the description or photos',
  'Ordered by mistake',
  'Other',
];

/** Days the customer has to ask for a return, send the item back, or ask the admin (match the SQL). */
export const RETURN_DAYS = 7;
const DAY_MS = 24 * 60 * 60 * 1000;

const TONES = {
  waiting: 'bg-amber-50 text-amber-900 border-amber-200',
  moving: 'bg-blue-50 text-blue-900 border-blue-200',
  done: 'bg-green-50 text-green-900 border-green-200',
  closed: 'bg-gray-50 text-gray-700 border-gray-200',
  admin: 'bg-purple-50 text-purple-900 border-purple-200',
};

/** True when an approved return needs the item back before the refund. */
export const needsItemBack = (request) => request?.kind === 'return' && request?.return_item === true;

/**
 * The headline for a request, worded for whoever is looking at it.
 * role: 'buyer' | 'seller' | 'admin'
 */
export const describeReturnStatus = (request, role = 'buyer') => {
  const buyer = role === 'buyer';
  const admin = role === 'admin';
  switch (request?.status) {
    case 'requested':
      return {
        label: buyer || admin ? 'Waiting for the shop to answer' : 'Waiting for your answer',
        tone: TONES.waiting,
      };
    case 'approved':
      if (needsItemBack(request)) {
        return {
          label: buyer ? 'Approved: please send the item back' : 'Approved: waiting for the customer to send it back',
          tone: TONES.moving,
        };
      }
      return { label: 'Approved: refund in progress', tone: TONES.moving };
    case 'returning':
      return {
        label:
          buyer || admin ? 'Item sent back: waiting for the shop to receive it' : 'Item on its way back to you',
        tone: TONES.moving,
      };
    case 'received':
      return { label: 'Shop received the item: refund in progress', tone: TONES.moving };
    case 'refunded':
      return { label: 'Refunded', tone: TONES.done };
    case 'declined':
      return { label: 'Declined', tone: TONES.closed };
    case 'disputed':
      return { label: 'Being reviewed by the CONNECT-Daet admin', tone: TONES.admin };
    case 'withdrawn':
      return { label: buyer ? 'You withdrew this request' : 'Withdrawn by the customer', tone: TONES.closed };
    default:
      return { label: 'Request', tone: TONES.closed };
  }
};

/** Steps already in progress block a new request for the same order. */
const OPEN_STATUSES = ['requested', 'approved', 'returning', 'received', 'disputed', 'refunded'];

/** Whether this order can get a Return / Refund request right now. */
export const canRequestReturn = (order, existing) => {
  if (!order || order.payment_status === 'refunded') return false;
  if (existing && OPEN_STATUSES.includes(existing.status)) return false;
  // The admin's ruling on a dispute is final for that order.
  if (existing?.escalated && existing.kind === 'return' && order.status === 'delivered') return false;
  if (order.status === 'delivered') {
    const since = order.delivered_at || order.updated_at;
    return !since || Date.now() - new Date(since).getTime() < RETURN_DAYS * DAY_MS;
  }
  return order.payment_status === 'paid' && ['pending', 'confirmed', 'processing'].includes(order.status);
};

/** A declined return the customer may still send to the admin. */
export const canEscalateReturn = (request) =>
  Boolean(request) &&
  request.kind === 'return' &&
  request.status === 'declined' &&
  !request.escalated &&
  (!request.resolved_at || Date.now() - new Date(request.resolved_at).getTime() < RETURN_DAYS * DAY_MS);

/** The customer may withdraw until the item is on its way back. */
export const canWithdrawReturn = (request) =>
  Boolean(request) &&
  (['requested', 'disputed'].includes(request.status) ||
    (request.status === 'approved' && request.kind === 'return'));

/** The shop may close a return once the customer had 7 days to send it back. */
export const canCloseUnreturned = (request) =>
  Boolean(request) &&
  request.status === 'approved' &&
  needsItemBack(request) &&
  Date.now() - new Date(request.approved_at || request.updated_at).getTime() >= RETURN_DAYS * DAY_MS;

/** The last day the customer can send an approved item back. */
export const sendBackDeadline = (request) => {
  const from = request?.approved_at || request?.updated_at;
  return from ? new Date(new Date(from).getTime() + RETURN_DAYS * DAY_MS) : null;
};

/** { [orderId]: latest request } for the orders this account can see. */
export const fetchReturnRequests = async () => {
  const { data, error } = await supabase
    .from('shop_return_requests')
    .select('*')
    .order('created_at', { ascending: false });
  if (error) {
    if (!isMissing(error)) console.warn('Return requests unavailable:', error.message);
    return {};
  }
  const byOrder = {};
  (data || []).forEach((request) => {
    if (!byOrder[request.order_id]) byOrder[request.order_id] = request;
  });
  return byOrder;
};

export const requestReturn = (orderId, { reason, details, photos }) =>
  call('request_return', { p_order_id: orderId, p_reason: reason, p_details: details || null, p_photos: photos || [] });

/**
 * Approve or decline. For a return, `returnItem` says whether the customer
 * must send the item back first, and `returnAddress` where to (blank uses
 * the shop's address).
 */
export const respondReturn = async (
  requestId,
  approve,
  note,
  { kind = 'return', returnItem = true, returnAddress = '' } = {}
) => {
  try {
    return await call(
      'respond_return',
      {
        p_request_id: requestId,
        p_approve: approve,
        p_note: note || null,
        p_return_item: returnItem,
        p_return_address: returnAddress?.trim() || null,
      },
      SHIPPING_NOT_SET_UP
    );
  } catch (error) {
    // Until supabase-return-shipping.sql runs, a decline or a cancel & refund
    // still works through the older version; approving a return needs the
    // new one, because it must say whether the item comes back.
    if (error.message === SHIPPING_NOT_SET_UP && (!approve || kind === 'cancel_refund')) {
      return call('respond_return', { p_request_id: requestId, p_approve: approve, p_note: note || null });
    }
    throw error;
  }
};

export const markReturnShipped = (requestId, tracking) =>
  call('mark_return_shipped', { p_request_id: requestId, p_tracking: tracking?.trim() || null }, SHIPPING_NOT_SET_UP);

export const confirmReturnReceived = (requestId, restock) =>
  call('confirm_return_received', { p_request_id: requestId, p_restock: Boolean(restock) }, SHIPPING_NOT_SET_UP);

export const withdrawReturn = (requestId) =>
  call('withdraw_return', { p_request_id: requestId }, SHIPPING_NOT_SET_UP);

export const escalateReturn = (requestId, reason) =>
  call('escalate_return', { p_request_id: requestId, p_reason: reason }, SHIPPING_NOT_SET_UP);

export const closeUnreturnedReturn = (requestId) =>
  call('close_unreturned_return', { p_request_id: requestId }, SHIPPING_NOT_SET_UP);

const REFUNDS_NOT_SET_UP = 'Refund records are not set up yet. Ask the admin to run supabase-refunds.sql in Supabase.';

/**
 * Record a refund made by hand: GCash / bank transfer (reference required),
 * cash at the shop, or an online refund already sent from the Xendit
 * dashboard (its rfd- id required).
 */
export const markOrderRefunded = (orderId, note, reference) =>
  call(
    'mark_order_refunded',
    { p_order_id: orderId, p_note: note || null, p_reference: reference?.trim() || null },
    REFUNDS_NOT_SET_UP
  );

/** Where a cash-order refund should go: 'gcash' | 'bank' | 'cash'. */
export const setRefundDestination = (requestId, { method, accountName, accountNumber }) =>
  call(
    'set_refund_destination',
    {
      p_request_id: requestId,
      p_method: method,
      p_account_name: accountName?.trim() || null,
      p_account_number: accountNumber?.trim() || null,
    },
    REFUNDS_NOT_SET_UP
  );

/** The admin refunds an online-paid order through Xendit (server route). */
export const sendXenditRefund = async (orderId) => {
  const {
    data: { session },
  } = await supabase.auth.getSession();
  if (!session?.access_token) throw new Error('Please sign in again.');

  const response = await fetch('/api/xendit/refund', {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${session.access_token}` },
    body: JSON.stringify({ orderId }),
  });
  const result = await response.json().catch(() => ({}));
  requestBadgeRefresh();
  if (!response.ok && response.status !== 202) {
    throw new Error(result.error || 'Could not send the refund.');
  }
  return result;
};

/** { [orderId]: refunds newest first } for the orders this account can see. */
export const fetchRefunds = async () => {
  const { data, error } = await supabase.from('shop_refunds').select('*').order('created_at', { ascending: false });
  if (error) {
    if (!isMissing(error)) console.warn('Refunds unavailable:', error.message);
    return {};
  }
  const byOrder = {};
  (data || []).forEach((refund) => {
    (byOrder[refund.order_id] = byOrder[refund.order_id] || []).push(refund);
  });
  return byOrder;
};

export const REFUND_METHOD_LABEL = {
  xendit: 'Original online payment',
  gcash: 'GCash',
  bank: 'Bank transfer',
  cash: 'Cash at the shop',
};

/** What the customer gets back for an order: what they actually paid for it. */
export const refundAmountFor = (order) => Number(order?.total_amount) || 0;

export const replyToReview = (reviewId, reply) => call('reply_to_review', { p_review_id: reviewId, p_reply: reply });

export const moderateReview = (reviewId, action) => call('moderate_review', { p_review_id: reviewId, p_action: action });
