package com.example.service

import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.example.MainActivity
import com.example.R
import com.example.ui.incoming.IncomingOrderActivity
import com.example.util.NotificationHelper
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow

class OrderAlarmService : Service() {

    private var mediaPlayer: MediaPlayer? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val handler = Handler(Looper.getMainLooper())
    private var stopRunnable: Runnable? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action

        if (action == ACTION_STOP_ALARM) {
            Log.d(TAG, "OrderAlarmService received STOP_ALARM action")
            stopAlarmInternal()
            stopSelf()
            // The vendor handled the alert: close the full-screen order screen too.
            _alarmHandled.tryEmit(Unit)
            return START_NOT_STICKY
        }

        val orderId = intent?.getStringExtra(EXTRA_ORDER_ID) ?: "order_${System.currentTimeMillis()}"
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "New Order Received"
        val body = intent?.getStringExtra(EXTRA_BODY) ?: "Open app immediately to prepare order"
        // a guest at a table needs something: the Tables screen shows it, there is no order to open
        val target = intent?.getStringExtra(EXTRA_TARGET) ?: "orders"
        val ringMs = intent?.getLongExtra(EXTRA_RING_MS, ALARM_DURATION_MS) ?: ALARM_DURATION_MS
        val fullScreen = intent?.getBooleanExtra(EXTRA_FULL_SCREEN, true) ?: true

        Log.d(TAG, "OrderAlarmService starting foreground alarm for order: $orderId")

        // 1. Ensure notification channels are registered
        NotificationHelper.createNotificationChannels(this)

        // 2. Build high priority notification
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            putExtra("NAVIGATE_TO", target)
            if (target == "orders") {
                putExtra("order_id", orderId)
                putExtra("SELECTED_ORDER_ID", orderId)
            }
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val openAppPendingIntent = PendingIntent.getActivity(
            this,
            orderId.hashCode(),
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val dismissIntent = Intent(this, OrderAlarmService::class.java).apply {
            this.action = ACTION_STOP_ALARM
        }
        val dismissPendingIntent = PendingIntent.getService(
            this,
            orderId.hashCode() + 1,
            dismissIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, NotificationHelper.CHANNEL_ID_NEW_ORDERS)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setContentIntent(openAppPendingIntent)
            .setDeleteIntent(dismissPendingIntent)
            .addAction(R.drawable.ic_notification, if (target == "orders") "Open Order" else "Open", openAppPendingIntent)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop Sound", dismissPendingIntent)
            .setAutoCancel(true)
            .setOngoing(false)
            .setSound(null) // Sound played by MediaPlayer on ALARM stream

        // Full-screen order screen (display only, it plays no sound). Android shows it over the
        // lock screen; when the phone is in use, or the permission is off, it falls back to the
        // heads-up notification above.
        if (fullScreen && NotificationHelper.canUseFullScreenIntent(this)) {
            val fullScreenIntent = IncomingOrderActivity.newIntent(this, orderId, title, body)
            val fullScreenPendingIntent = PendingIntent.getActivity(
                this,
                orderId.hashCode() + 2,
                fullScreenIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.setFullScreenIntent(fullScreenPendingIntent, true)
        }
        val notification: Notification = builder.build()

        // 3. Promote to Foreground Service
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error starting foreground service: ${e.message}", e)
        }

        // 4. Keep the CPU awake while the alarm rings so it is not cut short on a locked phone
        try {
            val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
            wakeLock = powerManager?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VendorApp:OrderAlarmWakeLock")?.apply {
                setReferenceCounted(false)
                acquire(ringMs + 5_000L)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Notice acquiring wake lock: ${e.message}")
        }

        // 5. Ring on the ALARM audio stream (the 10-second sound loops)
        playAlertSound()

        // 6. Stop ringing after 1 minute, or earlier for a table (replace any timer left from a previous order)
        stopRunnable?.let { handler.removeCallbacks(it) }
        stopRunnable = Runnable {
            Log.d(TAG, "Alarm duration reached, stopping alarm service")
            stopAlarmInternal()
            stopSelf()
        }
        handler.postDelayed(stopRunnable!!, ringMs)

        return START_NOT_STICKY
    }

    private fun playAlertSound() {
        try {
            mediaPlayer?.release()
            mediaPlayer = MediaPlayer().apply {
                val afd = resources.openRawResourceFd(R.raw.order_alert_sound)
                setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                afd.close()
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                // Loops until the 1-minute timer or the vendor stops it
                isLooping = true
                prepare()
                start()
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to initialize MediaPlayer for order alert", e)
            stopAlarmInternal()
            stopSelf()
        }
    }

    private fun stopAlarmInternal() {
        try {
            stopRunnable?.let { handler.removeCallbacks(it) }
            stopRunnable = null

            mediaPlayer?.let {
                if (it.isPlaying) {
                    it.stop()
                }
                it.release()
            }
            mediaPlayer = null

            wakeLock?.let {
                if (it.isHeld) {
                    it.release()
                }
            }
            wakeLock = null

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_DETACH)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(false)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping alarm: ${e.message}")
        }
    }

    override fun onDestroy() {
        stopAlarmInternal()
        isRunning = false
        super.onDestroy()
    }

    companion object {
        private const val TAG = "OrderAlarmService"
        const val NOTIFICATION_ID = 9001
        const val ACTION_START_ALARM = "com.example.action.START_ORDER_ALARM"
        const val ACTION_STOP_ALARM = "com.example.action.STOP_ORDER_ALARM"
        const val EXTRA_ORDER_ID = "extra_order_id"
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_BODY = "extra_body"
        private const val EXTRA_TARGET = "extra_target"
        private const val EXTRA_RING_MS = "extra_ring_ms"
        private const val EXTRA_FULL_SCREEN = "extra_full_screen"

        /** How long a new-order alarm rings unless the vendor acts first. */
        const val ALARM_DURATION_MS = 60_000L

        @Volatile
        private var isRunning = false

        private val _alarmHandled = MutableSharedFlow<Unit>(extraBufferCapacity = 1)

        /** Emits when the vendor stops the alarm (Stop Sound, opening the order, Start Preparing...). */
        val alarmHandled: SharedFlow<Unit> = _alarmHandled.asSharedFlow()

        /**
         * [target] is the screen the notification opens ("orders" or "tables"); [fullScreen] shows the order over the
         * lock screen with "Start preparing", which only the owner can use.
         */
        fun startAlarm(context: Context, orderId: String, title: String, body: String, target: String = "orders", ringMs: Long = ALARM_DURATION_MS, fullScreen: Boolean = target == "orders") {
            val intent = Intent(context, OrderAlarmService::class.java).apply {
                action = ACTION_START_ALARM
                putExtra(EXTRA_ORDER_ID, orderId)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_BODY, body)
                putExtra(EXTRA_TARGET, target)
                putExtra(EXTRA_RING_MS, ringMs)
                putExtra(EXTRA_FULL_SCREEN, fullScreen)
            }
            try {
                ContextCompat.startForegroundService(context, intent)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start foreground alarm service, using notification fallback", e)
                NotificationHelper.showNewOrderNotification(context, orderId, title, body, playSound = true, target = target)
            }
        }

        fun stopAlarm(context: Context) {
            NotificationHelper.stopLongAlertSound()
            if (!isRunning) return
            try {
                val intent = Intent(context, OrderAlarmService::class.java).apply {
                    action = ACTION_STOP_ALARM
                }
                context.startService(intent)
            } catch (e: Exception) {
                Log.w(TAG, "Error requesting alarm stop: ${e.message}")
            }
        }
    }
}
