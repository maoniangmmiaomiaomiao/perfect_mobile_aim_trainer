package com.niketh.aimranked

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.Surface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "aimranked/gyro")
            .setStreamHandler(GyroStreamHandler(this))
    }
}

/**
 * Streams gyro aim input as [dYaw, dPitch, dt]: radians turned in *screen*
 * space since the previous event, and the seconds that covered.
 *
 * Uses the calibrated TYPE_GYROSCOPE (the OS removes bias), integrates with the
 * sensor's own nanosecond timestamps, and maps device axes to screen axes using
 * the live display rotation, so both landscape orientations aim correctly.
 * Yaw is positive turning right, pitch positive looking up.
 */
private class GyroStreamHandler(private val context: Context) :
    EventChannel.StreamHandler, SensorEventListener, DisplayManager.DisplayListener {

    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val displays = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var rotation = Surface.ROTATION_0
    private var lastNs = 0L

    // Integrated since the last flush. Samples arrive at ~200Hz; flushing at
    // most every 4ms keeps channel traffic bounded on sensors that run faster.
    private var accYaw = 0.0
    private var accPitch = 0.0
    private var accDt = 0.0

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val gyro = sensors.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        if (gyro == null) {
            events.error("NO_GYRO", "This device has no gyroscope", null)
            return
        }
        sink = events
        lastNs = 0L
        accYaw = 0.0
        accPitch = 0.0
        accDt = 0.0
        refreshRotation()
        // 180° landscape flips don't trigger a configuration change, so track
        // rotation through the display listener instead.
        displays.registerDisplayListener(this, main)
        // 5000us = 200Hz, the most Android 12+ allows without an extra permission.
        sensors.registerListener(this, gyro, 5000, main)
    }

    override fun onCancel(arguments: Any?) {
        sensors.unregisterListener(this)
        displays.unregisterDisplayListener(this)
        sink = null
    }

    override fun onSensorChanged(event: SensorEvent) {
        val out = sink ?: return
        val ns = event.timestamp
        if (lastNs == 0L) {
            lastNs = ns
            return
        }
        val dt = (ns - lastNs) / 1e9
        lastNs = ns
        if (dt <= 0.0 || dt > 0.1) return // first sample after a stall

        val wx = event.values[0].toDouble()
        val wy = event.values[1].toDouble()
        // Angular velocity about the screen's up and right axes. Device axes
        // are fixed to the natural (portrait) orientation: x right, y up.
        val wUp: Double
        val wRight: Double
        when (rotation) {
            Surface.ROTATION_90 -> { wUp = wx; wRight = -wy }   // top of device on the left
            Surface.ROTATION_180 -> { wUp = -wy; wRight = -wx }
            Surface.ROTATION_270 -> { wUp = -wx; wRight = wy }  // top of device on the right
            else -> { wUp = wy; wRight = wx }
        }
        // Right-hand rule: +wUp swings the back camera left, +wRight tilts it up.
        accYaw += -wUp * dt
        accPitch += wRight * dt
        accDt += dt
        if (accDt >= 0.004) {
            out.success(doubleArrayOf(accYaw, accPitch, accDt))
            accYaw = 0.0
            accPitch = 0.0
            accDt = 0.0
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onDisplayAdded(displayId: Int) {}
    override fun onDisplayRemoved(displayId: Int) {}
    override fun onDisplayChanged(displayId: Int) {
        if (displayId == Display.DEFAULT_DISPLAY) refreshRotation()
    }

    private fun refreshRotation() {
        rotation = displays.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: Surface.ROTATION_0
    }
}
