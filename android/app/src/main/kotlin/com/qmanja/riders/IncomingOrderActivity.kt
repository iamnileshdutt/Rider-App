package com.qmanja.riders

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.CountDownTimer
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Full-screen activity that displays incoming delivery order details.
 *
 * This activity is launched by the notification's fullScreenIntent when the
 * device is locked or the screen is off. It:
 * - Turns on the screen and shows over the lock screen
 * - Displays restaurant name, order details, amount
 * - Shows a countdown timer (45 seconds)
 * - Provides large Accept / Reject buttons
 * - Auto-dismisses when the timer expires
 *
 * Accept: dismisses notification, opens MainActivity with order data
 * Reject: dismisses notification, sends reject event to Flutter
 *
 * Uses base [Activity] (not AppCompatActivity) so it can use a non-AppCompat
 * theme without triggering "Theme.AppCompat required" errors.
 */
class IncomingOrderActivity : Activity() {

    companion object {
        private const val TAG = "IncomingOrderActivity"
        private const val TIMEOUT_MS = 45_000L
    }

    private var orderId: String? = null
    private var orderDataJson: String? = null
    private var countDownTimer: CountDownTimer? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var mediaPlayer: MediaPlayer? = null
    private var vibrator: Vibrator? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Ensure this activity shows on lock screen and turns on the display
        turnOnScreen()

        // Start ringtone sound and vibration
        startAlerts()

        setContentView(R.layout.activity_incoming_order)

        // Extract order data from intent
        orderId = intent.getStringExtra(OrderNotificationHelper.EXTRA_ORDER_ID)
        orderDataJson = intent.getStringExtra(OrderNotificationHelper.EXTRA_ORDER_DATA)

        val restaurantName = intent.getStringExtra("restaurantName") ?: "New Order"
        val orderDetails = intent.getStringExtra("orderDetails") ?: ""
        val amountText = intent.getStringExtra("amountText") ?: ""
        val customerName = intent.getStringExtra("customerName") ?: ""

        if (orderId == null) {
            Log.e(TAG, "No orderId in intent, finishing")
            finish()
            return
        }

        Log.d(TAG, "Showing full-screen order: $orderId")

        // Populate UI
        findViewById<TextView>(R.id.tv_restaurant_name).text = restaurantName
        findViewById<TextView>(R.id.tv_order_details).text = orderDetails
        findViewById<TextView>(R.id.tv_amount).text = amountText
        if (customerName.isNotEmpty()) {
            findViewById<TextView>(R.id.tv_customer_name).text = "Deliver to: $customerName"
        }

        // Wire up buttons
        findViewById<LinearLayout>(R.id.btn_accept_container).setOnClickListener {
            onAccept()
        }
        findViewById<LinearLayout>(R.id.btn_reject_container).setOnClickListener {
            onReject()
        }

        // Start countdown timer
        startCountdown()
    }

    /**
     * Turn on the screen and show over the lock screen.
     * Uses modern APIs on Android O+ and legacy flags on older versions.
     */
    private fun turnOnScreen() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
            keyguardManager.requestDismissKeyguard(this, null)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            )
        }

        // Acquire a wake lock to ensure the screen stays on
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.FULL_WAKE_LOCK or
            PowerManager.ACQUIRE_CAUSES_WAKEUP or
            PowerManager.ON_AFTER_RELEASE,
            "qmanja:incoming_order"
        )
        wakeLock?.acquire(TIMEOUT_MS + 5_000) // Release after timeout + buffer
    }

    /**
     * Play ringtone sound and vibrate to alert the rider.
     */
    private fun startAlerts() {
        // Play ringtone
        try {
            val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            mediaPlayer = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                        .build()
                )
                setDataSource(this@IncomingOrderActivity, ringtoneUri)
                isLooping = true
                prepare()
                start()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to play ringtone: $e")
        }

        // Vibrate with repeating pattern
        try {
            vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }

            val pattern = longArrayOf(0, 500, 200, 500, 200, 500)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                vibrator?.vibrate(pattern, 0)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to vibrate: $e")
        }
    }

    /**
     * Stop ringtone and vibration.
     */
    private fun stopAlerts() {
        try {
            mediaPlayer?.stop()
            mediaPlayer?.release()
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping media player: $e")
        }
        mediaPlayer = null

        try {
            vibrator?.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping vibrator: $e")
        }
        vibrator = null
    }

    private fun startCountdown() {
        val timerView = findViewById<TextView>(R.id.tv_timer)

        countDownTimer = object : CountDownTimer(TIMEOUT_MS, 1000) {
            override fun onTick(millisUntilFinished: Long) {
                val seconds = (millisUntilFinished / 1000).toInt()
                timerView.text = "Auto-reject in ${seconds}s"
            }

            override fun onFinish() {
                timerView.text = "Time's up!"
                onTimeout()
            }
        }.start()
    }

    private fun onAccept() {
        Log.d(TAG, "Order accepted: $orderId")

        countDownTimer?.cancel()
        stopAlerts()

        // Dismiss the notification
        orderId?.let { OrderNotificationHelper.dismissNotification(this, it) }

        // Launch MainActivity with accept action (same as AcceptOrderReceiver)
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            action = OrderNotificationHelper.ACTION_ACCEPT
            putExtra(OrderNotificationHelper.EXTRA_ORDER_ID, orderId)
            putExtra(OrderNotificationHelper.EXTRA_ORDER_DATA, orderDataJson)
        }
        startActivity(launchIntent)
        finish()
    }

    private fun onReject() {
        Log.d(TAG, "Order rejected: $orderId")

        countDownTimer?.cancel()
        stopAlerts()

        // Dismiss the notification
        orderId?.let { OrderNotificationHelper.dismissNotification(this, it) }

        // Send reject event via RejectOrderReceiver's callback (if available)
        orderId?.let { id ->
            RejectOrderReceiver.onRejectCallback?.invoke(id)
        }

        finish()
    }

    private fun onTimeout() {
        Log.d(TAG, "Order timed out: $orderId")

        stopAlerts()

        // Treat timeout as rejection
        orderId?.let { OrderNotificationHelper.dismissNotification(this, it) }
        orderId?.let { id ->
            RejectOrderReceiver.onRejectCallback?.invoke(id)
        }

        finish()
    }

    override fun onDestroy() {
        super.onDestroy()
        countDownTimer?.cancel()
        countDownTimer = null
        stopAlerts()

        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error releasing wake lock: $e")
        }
        wakeLock = null
    }

    /**
     * Prevent accidental back press from dismissing without action.
     * User must tap Accept or Reject.
     */
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // Do nothing - force user to tap Accept or Reject
    }
}
