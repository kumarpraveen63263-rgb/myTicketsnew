import * as admin from 'firebase-admin';
import * as functions from 'firebase-functions';
import * as crypto from 'crypto';
import Razorpay = require('razorpay');

admin.initializeApp();
const db = admin.firestore();

// Pricing constants strictly owned by backend
const CONVENIENCE_FEE_PER_TICKET = 30.0;
const GST_RATE = 0.18; // 18%
const HOLD_DURATION_MS = 10 * 60 * 1000; // 10 minutes

/**
 * 1. ATOMIC SEAT HOLD
 *
 * Reserves all requested seats simultaneously inside a single Firestore transaction.
 * Guarantees that concurrent attempts for the same seat result in exactly one winner.
 */
export const holdSeats = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError(
      'unauthenticated',
      'User must be authenticated to hold seats.'
    );
  }

  const userId = context.auth.uid;
  const { showId, seatIds, referenceId, title, venue, date, time, screen, imageUrl } = data;

  if (!showId || !Array.isArray(seatIds) || seatIds.length === 0) {
    throw new functions.https.HttpsError(
      'invalid-argument',
      'showId and non-empty seatIds array are required.'
    );
  }

  if (new Set(seatIds).size !== seatIds.length ||
      seatIds.some(id => typeof id !== 'string' || !id || id.includes('/'))) {
    throw new functions.https.HttpsError('invalid-argument', 'Invalid or duplicate seat IDs.');
  }
  if (seatIds.length > 10) {
    throw new functions.https.HttpsError(
      'invalid-argument',
      'Maximum 10 seats allowed per booking transaction.'
    );
  }

  const showRef = db.collection('shows').doc(showId);
  const now = Date.now();
  const holdExpiresAt = now + HOLD_DURATION_MS;

  return await db.runTransaction(async (transaction) => {
    // 1. Read all seat documents
    const seatRefs = seatIds.map((id) => showRef.collection('seats').doc(id));
    const seatSnapshots = await Promise.all(seatRefs.map((ref) => transaction.get(ref)));

    let calculatedSubtotal = 0;

    for (let i = 0; i < seatSnapshots.length; i++) {
      const snap = seatSnapshots[i];
      const seatId = seatIds[i];

      if (snap.exists) {
        const seatData = snap.data()!;
        const isCurrentlyHeld =
          seatData.status === 'held' &&
          seatData.holdExpiresAt &&
          seatData.holdExpiresAt.toMillis() > now;

        const isBooked = seatData.status === 'booked';

        if (isCurrentlyHeld || isBooked) {
          throw new functions.https.HttpsError(
            'already-exists',
            `Seat ${seatId} is no longer available. Please select another seat.`
          );
        }

        if (!Number.isFinite(seatData.price) || seatData.price <= 0) {
          throw new functions.https.HttpsError('failed-precondition', 'Seat price unavailable.');
        }
        calculatedSubtotal += seatData.price;
      } else {
        throw new functions.https.HttpsError('not-found', 'Seat unavailable.');
      }
    }

    // 2. Server-side fee and tax calculations
    const convenienceFee = seatIds.length * CONVENIENCE_FEE_PER_TICKET;
    const gst = Math.round((calculatedSubtotal + convenienceFee) * GST_RATE * 100) / 100;
    const totalAmount = Math.round((calculatedSubtotal + convenienceFee + gst) * 100) / 100;

    // 3. Mark all seats as held
    const bookingRef = db.collection('users').doc(userId).collection('bookings').doc();
    const expiresTimestamp = admin.firestore.Timestamp.fromMillis(holdExpiresAt);
    for (const ref of seatRefs) {
      transaction.set(
        ref,
        {
          status: 'held',
          heldBy: userId,
          holdId: bookingRef.id,
          holdExpiresAt: expiresTimestamp,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
    }

    // 4. Create authoritative pending booking
    const holdData = {
      id: bookingRef.id,
      bookingId: `MT${Date.now().toString().slice(-6)}${Math.random().toString(36).substring(2, 5).toUpperCase()}`,
      userId,
      showId,
      type: 'movie',
      referenceId: referenceId || '',
      title: title || 'Movie Booking',
      imageUrl: imageUrl || '',
      venue: venue || '',
      date: date || new Date().toISOString(),
      time: time || '',
      screen: screen || 'Screen 1',
      seats: seatIds,
      quantity: seatIds.length,
      subtotal: calculatedSubtotal,
      convenienceFee,
      gst,
      discount: 0,
      totalAmount,
      status: 'held',
      holdExpiresAt: expiresTimestamp,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    };

    transaction.set(bookingRef, holdData);

    return {
      success: true,
      holdId: bookingRef.id,
      bookingId: holdData.bookingId,
      subtotal: calculatedSubtotal,
      convenienceFee,
      gst,
      totalAmount,
      holdExpiresAt,
    };
  });
});

/**
 * 2. CREATE PAYMENT ORDER
 *
 * Verifies that the hold is still valid and creates an authentic order on Razorpay
 * using backend server credentials.
 */
export const createPaymentOrder = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError('unauthenticated', 'User must be authenticated.');
  }

  const userId = context.auth.uid;
  const { holdId, promoCode } = data;

  if (!holdId) {
    throw new functions.https.HttpsError('invalid-argument', 'holdId is required.');
  }

  const bookingRef = db.collection('users').doc(userId).collection('bookings').doc(holdId);
  const bookingSnap = await bookingRef.get();

  if (!bookingSnap.exists) {
    throw new functions.https.HttpsError('not-found', 'Booking hold not found.');
  }

  const booking = bookingSnap.data()!;
  const now = Date.now();

  if (booking.status !== 'held' || booking.holdExpiresAt.toMillis() <= now) {
    throw new functions.https.HttpsError(
      'deadline-exceeded',
      'Seat hold has expired. Please select seats again.'
    );
  }

  // Calculate promo discount on server
  let discount = 0;
  if (promoCode && typeof promoCode === 'string') {
    const code = promoCode.toUpperCase().trim();
    if (code === 'FIRST100') {
      discount = Math.min(100, booking.subtotal);
    } else {
      throw new functions.https.HttpsError('invalid-argument', 'Coupon unavailable for this show.');
    }
  }

  const finalAmount = Math.max(0, Math.round((booking.totalAmount - discount) * 100) / 100);
  const amountInPaise = Math.round(finalAmount * 100);

  // Initialize Razorpay SDK using server environment variables
  const razorpayKeyId = process.env.RAZORPAY_KEY_ID || functions.config().razorpay?.key_id;
  const razorpayKeySecret = process.env.RAZORPAY_KEY_SECRET || functions.config().razorpay?.key_secret;

  if (!razorpayKeyId || !razorpayKeySecret || !process.env.QR_SIGNING_SECRET) {
    throw new functions.https.HttpsError('failed-precondition', 'Payment configuration missing.');
  }
  // Claim the hold before the external call. Concurrent requests cannot create a second order.
  await db.runTransaction(async transaction => {
    const current = (await transaction.get(bookingRef)).data();
    if (!current || current.status !== 'held' || current.holdExpiresAt.toMillis() <= Date.now()) {
      throw new functions.https.HttpsError('failed-precondition', 'Hold already claimed or expired.');
    }
    transaction.update(bookingRef, {status: 'creating_order'});
  });
  const instance = new Razorpay({key_id: razorpayKeyId, key_secret: razorpayKeySecret});
  const order = await instance.orders.create({
    amount: amountInPaise, currency: 'INR', receipt: holdId,
    notes: {userId, bookingId: booking.bookingId},
  });
  const razorpayOrderId = order.id;
  await bookingRef.update({
    status: 'payment_pending', discount, finalAmount, razorpayOrderId,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });

  return {
    orderId: razorpayOrderId,
    amountInPaise,
    currency: 'INR',
    discount,
    finalAmount,
    keyId: razorpayKeyId,
  };
});

/**
 * 3. VERIFY PAYMENT (Client completion hook)
 *
 * Validates HMAC signature of the transaction before granting ticket.
 */
export const verifyPayment = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError('unauthenticated', 'User must be authenticated.');
  }

  const userId = context.auth.uid;
  const { holdId, razorpayOrderId, razorpayPaymentId, razorpaySignature } = data;

  const bookingRef = db.collection('users').doc(userId).collection('bookings').doc(holdId);
  const razorpayKeySecret = process.env.RAZORPAY_KEY_SECRET || functions.config().razorpay?.key_secret;
  const qrSecret = process.env.QR_SIGNING_SECRET;
  if (!razorpayKeySecret || !qrSecret) {
    throw new functions.https.HttpsError('failed-precondition', 'Payment configuration missing.');
  }
  if (typeof razorpayOrderId !== 'string' || !razorpayOrderId ||
      typeof razorpayPaymentId !== 'string' || !razorpayPaymentId ||
      typeof razorpaySignature !== 'string' || !/^[0-9a-f]{64}$/i.test(razorpaySignature)) {
    throw new functions.https.HttpsError('permission-denied', 'Invalid payment details.');
  }
  const expected = crypto.createHmac('sha256', razorpayKeySecret)
    .update(`${razorpayOrderId}|${razorpayPaymentId}`).digest();
  if (!crypto.timingSafeEqual(expected, Buffer.from(razorpaySignature, 'hex'))) {
    throw new functions.https.HttpsError('permission-denied', 'Payment signature verification failed.');
  }

  return db.runTransaction(async transaction => {
    const booking = (await transaction.get(bookingRef)).data();
    if (!booking || booking.razorpayOrderId !== razorpayOrderId) {
      throw new functions.https.HttpsError('permission-denied', 'Order mismatch.');
    }
    if (booking.status === 'upcoming' && booking.paymentId === razorpayPaymentId) {
      return {success: true, bookingId: booking.bookingId, qrToken: booking.qrToken, status: 'upcoming'};
    }
    if (booking.status !== 'payment_pending' || booking.holdExpiresAt.toMillis() <= Date.now()) {
      throw new functions.https.HttpsError('failed-precondition', 'Hold expired or unavailable.');
    }
    const showRef = db.collection('shows').doc(booking.showId);
    const seats = await Promise.all(booking.seats.map((id: string) =>
      transaction.get(showRef.collection('seats').doc(id))));
    if (seats.some(seat => {
      const data = seat.data();
      return !data || data.status !== 'held' || data.holdId !== holdId || data.heldBy !== userId ||
        data.holdExpiresAt.toMillis() <= Date.now();
    })) {
      throw new functions.https.HttpsError('failed-precondition', 'Seat hold lost.');
    }
    const qrPayload = `${booking.bookingId}:${userId}:${Date.now()}`;
    const qrSignature = crypto.createHmac('sha256', qrSecret).update(qrPayload).digest('hex');
    const signedTicketToken = `${qrPayload}:${qrSignature}`;
    // Lock seats permanently
    for (const seatId of booking.seats) {
      transaction.set(
        showRef.collection('seats').doc(seatId),
        {
          status: 'booked',
          bookedBy: userId,
          bookingId: booking.id,
          heldBy: admin.firestore.FieldValue.delete(),
          holdId: admin.firestore.FieldValue.delete(),
          holdExpiresAt: admin.firestore.FieldValue.delete(),
          bookedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
    }

    transaction.update(bookingRef, {
      status: 'upcoming',
      paymentId: razorpayPaymentId,
      qrToken: signedTicketToken,
      confirmedAt: admin.firestore.FieldValue.serverTimestamp(),
    });

    // Reward points increment
    transaction.set(
      db.collection('users').doc(userId),
      {
        bookingsCount: admin.firestore.FieldValue.increment(1),
        rewardPoints: admin.firestore.FieldValue.increment(booking.quantity * 10),
      },
      { merge: true }
    );
    return {success: true, bookingId: booking.bookingId, qrToken: signedTicketToken, status: 'upcoming'};
  });
});

/**
 * 4. RELEASE EXPIRED HOLDS (Scheduled cron runner)
 *
 * Automatically frees seats that were held but never paid for within 10 minutes.
 */
export const releaseExpiredHolds = functions.pubsub.schedule('every 5 minutes').onRun(async () => {
  const now = admin.firestore.Timestamp.now();
  const expiredSeatsQuery = await db
    .collectionGroup('seats')
    .where('status', '==', 'held')
    .where('holdExpiresAt', '<=', now)
    .get();

  if (expiredSeatsQuery.empty) {
    return null;
  }

  for (const doc of expiredSeatsQuery.docs) {
    await db.runTransaction(async transaction => {
      const current = (await transaction.get(doc.ref)).data();
      if (current?.status === 'held' && current.holdExpiresAt.toMillis() <= Date.now()) {
        transaction.update(doc.ref, {
          status: 'available',
          heldBy: admin.firestore.FieldValue.delete(),
          holdId: admin.firestore.FieldValue.delete(),
          holdExpiresAt: admin.firestore.FieldValue.delete(),
        });
      }
    });
  }
  return null;
});
