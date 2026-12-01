import { NextResponse } from 'next/server';
import {
  applyRefundStatus,
  createRefund,
  supabaseAdmin,
  userFromRequest,
  xenditIsConfigured,
} from '@/lib/xendit.server';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * POST /api/xendit/refund  { orderId }
 *
 * The CONNECT-Daet admin refunds an order that was paid online. The amount
 * is never taken from the browser: xendit_refund_begin() reads what the
 * customer paid for that order, checks the order is due a refund, and
 * records a pending refund first. The order is only marked refunded when
 * Xendit says SUCCEEDED (here, or later in the refund.succeeded webhook).
 */
export async function POST(request) {
  if (!xenditIsConfigured()) {
    return NextResponse.json({ error: 'Online payment is not set up yet.' }, { status: 503 });
  }

  const admin = supabaseAdmin();
  const user = await userFromRequest(request, admin);
  if (!user) {
    return NextResponse.json({ error: 'Please sign in again.' }, { status: 401 });
  }

  let body;
  try {
    body = await request.json();
  } catch (error) {
    return NextResponse.json({ error: 'Invalid request.' }, { status: 400 });
  }
  const orderId = String(body?.orderId || '');
  if (!UUID.test(orderId)) {
    return NextResponse.json({ error: 'Invalid order.' }, { status: 400 });
  }

  // Checks the admin role, the order, and that no refund is already live.
  const { data: started, error: startError } = await admin.rpc('xendit_refund_begin', {
    p_order_id: orderId,
    p_admin_id: user.id,
  });
  if (startError) {
    const status = startError.code === '42501' ? 403 : 409;
    return NextResponse.json({ error: startError.message }, { status });
  }

  let refund;
  try {
    refund = await createRefund({
      paymentId: started.payment_id,
      referenceId: started.reference_id,
      amount: started.amount,
      orderId,
    });
  } catch (error) {
    // Xendit refused it (a 4xx other than a duplicate): nothing was created
    // there, so record the failure and let the admin retry. A timeout, a 5xx
    // or a network error may still have created it: leave it pending for the
    // refund webhook to settle (xendit_refund_begin() releases a pending
    // refund that got no answer within an hour).
    const refused = error.status >= 400 && error.status < 500 && error.code !== 'DUPLICATE_ERROR';
    if (refused) {
      await admin.rpc('xendit_refund_update', {
        p_reference_id: started.reference_id,
        p_provider_refund_id: null,
        p_status: 'FAILED',
        p_failure: [error.code, error.message].filter(Boolean).join(': '),
      });
    }
    console.error('Xendit refund failed:', error.status, error.code, error.message);
    return NextResponse.json(
      refused
        ? { error: `Xendit could not send the refund: ${error.message}`, code: error.code || null }
        : { status: 'pending', error: 'No clear answer from Xendit yet. The refund stays "processing" until Xendit confirms it.' },
      { status: refused ? 400 : 202 }
    );
  }

  try {
    const result = await applyRefundStatus(admin, { ...refund, reference_id: started.reference_id });
    return NextResponse.json({ status: result, refundId: refund.refund_id, xenditStatus: refund.status });
  } catch (error) {
    console.error('Refund created in Xendit but not saved:', error);
    // The webhook will save it; tell the admin it is in progress.
    return NextResponse.json({ status: 'pending', refundId: refund.refund_id });
  }
}
