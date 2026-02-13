package com.qmanja.riders

import android.util.Log
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONArray
import org.json.JSONObject

/**
 * Custom FirebaseMessagingService that shows our native custom notification
 * with "Accept" / "Reject" buttons instead of relying on the Dart background
 * handler (which uses CallKit and shows "Answer" / "Decline").
 *
 * This service runs even when the app is terminated. It:
 * 1. Receives the FCM data message
 * 2. Shows the native notification with custom buttons
 * 3. The Dart background handler ALSO runs and persists the order
 *
 * The Dart handler still persists the order to SharedPreferences for
 * state restoration. This service only handles the notification display.
 */
class OrderFirebaseMessagingService : FirebaseMessagingService() {

    companion object {
        private const val TAG = "OrderFCMService"
    }

    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)

        val data = message.data
        if (data.isEmpty()) {
            Log.d(TAG, "Empty message data, skipping")
            return
        }

        Log.d(TAG, "Message received: ${message.messageId}")

        // Check rider status before showing notification
        val uid = FirebaseAuth.getInstance().currentUser?.uid
        if (uid == null) {
            Log.d(TAG, "No authenticated user, skipping notification")
            return
        }

        val businessId = data["business_id"] ?: ""

        // Fetch rider doc to check isActive and businessIds
        FirebaseFirestore.getInstance()
            .collection("riders")
            .document(uid)
            .get()
            .addOnSuccessListener { doc ->
                val riderData = doc.data
                val isActive = riderData?.get("isActive") as? Boolean ?: false
                @Suppress("UNCHECKED_CAST")
                val businessIds = riderData?.get("businessIds") as? List<String> ?: emptyList()

                if (!isActive) {
                    Log.d(TAG, "Rider is offline (isActive=false), skipping notification")
                    return@addOnSuccessListener
                }

                if (businessId.isNotEmpty() && businessIds.isNotEmpty() && !businessIds.contains(businessId)) {
                    Log.d(TAG, "Order business_id=$businessId not in rider's businessIds=$businessIds, skipping")
                    return@addOnSuccessListener
                }

                showOrderNotification(data)
            }
            .addOnFailureListener { e ->
                Log.w(TAG, "Failed to check rider status, showing notification anyway: $e")
                showOrderNotification(data)
            }
    }

    private fun showOrderNotification(data: Map<String, String>) {
        try {
            val orderId = data["order_id"] ?: "ORD-${System.currentTimeMillis()}"
            val restaurantName = data["restaurant_name"] ?: "Unknown Restaurant"
            val customerName = data["customer_name"] ?: "Customer"
            val totalAmount = data["total_amount"]?.toDoubleOrNull() ?: 0.0
            val subtitle = data["subtitle"] ?: ""
            val orderType = data["order_type"] ?: "Delivery"
            val itemsJson = data["items"] ?: "[]"

            val itemsCount = try {
                JSONArray(itemsJson).length()
            } catch (_: Exception) {
                0
            }

            val itemsText = "$itemsCount item${if (itemsCount != 1) "s" else ""}"
            val amountText = "\u20B9${"%.2f".format(totalAmount)}"
            val distanceText = if (subtitle.contains("km")) {
                subtitle.split("\u2022").firstOrNull()?.trim() ?: subtitle
            } else {
                subtitle
            }
            val orderDetails = "$itemsText \u2022 $distanceText"

            val orderDataJson = JSONObject().apply {
                put("id", orderId)
                put("orderType", orderType)
                put("restaurantName", restaurantName)
                put("customerName", customerName)
                put("subtitle", subtitle)
                put("status", "pending")
                put("totalAmount", totalAmount)
                put("items", JSONArray(itemsJson))
                put("createdAt", System.currentTimeMillis().toString())
                put("receivedAt", System.currentTimeMillis().toString())
                put("timeoutSeconds", 45)
            }.toString()

            OrderNotificationHelper.showNotification(
                context = applicationContext,
                orderId = orderId,
                restaurantName = restaurantName,
                orderDetails = orderDetails,
                amountText = amountText,
                orderDataJson = orderDataJson,
                customerName = customerName
            )

            Log.d(TAG, "Custom notification shown for order: $orderId")

        } catch (e: Exception) {
            Log.e(TAG, "Failed to show custom notification", e)
        }
    }
}
