package com.restaurant.pos

import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.StatFs
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.IOException
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var printerChannel: MethodChannel? = null
    private var printerConnection: PrinterConnection? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(
            messenger, "restaurant_pos/storage", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            val path = call.arguments as? String
            if (call.method == "availableBytes" && path != null) {
                try {
                    result.success(StatFs(path).availableBytes)
                } catch (error: IllegalArgumentException) {
                    result.success(null)
                }
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(messenger, "restaurant_pos/bluetooth")
            .setMethodCallHandler { call, result ->
                if (call.method == "openBluetoothSettings") {
                    try {
                        startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        result.success(null)
                    } catch (error: ActivityNotFoundException) {
                        result.error("settings_unavailable", error.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }

        val connection = PrinterConnection(getSystemService(BluetoothManager::class.java))
        printerConnection = connection
        printerChannel = MethodChannel(
            messenger,
            "restaurant_pos/android_printer",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "connect" -> result.success(call.arguments<String>()?.let(connection::connect) ?: false)
                    "connectionstatus" -> result.success(connection.isConnected)
                    "writebytes" -> result.success(call.arguments<ByteArray>()?.let(connection::write) ?: false)
                    "disconnect" -> {
                        connection.disconnect()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        printerChannel?.setMethodCallHandler(null)
        printerChannel = null
        printerConnection?.dispose()
        printerConnection = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

// Nearby Devices permissions are checked before connecting in PrinterController.
@SuppressLint("MissingPermission")
private class PrinterConnection(private val manager: BluetoothManager?) {
    private val lock = Any()
    private var socket: BluetoothSocket? = null
    private var disposed = false

    val isConnected: Boolean
        get() = synchronized(lock) { socket?.isConnected == true }

    fun connect(address: String): Boolean {
        disconnect()
        return try {
            val adapter = manager?.adapter ?: return false
            val candidate = adapter.getRemoteDevice(address).createRfcommSocketToServiceRecord(SPP_UUID)
            if (!synchronized(lock) {
                    if (disposed) false else {
                        socket = candidate
                        true
                    }
                }) {
                closeSocket(candidate)
                return false
            }
            adapter.cancelDiscovery()
            candidate.connect()
            isConnected
        } catch (error: IOException) {
            disconnect()
            false
        } catch (error: SecurityException) {
            disconnect()
            false
        } catch (error: IllegalArgumentException) {
            disconnect()
            false
        }
    }

    fun write(bytes: ByteArray): Boolean {
        val active = synchronized(lock) { socket } ?: return false
        return try {
            val output = active.outputStream
            // ESC/POS graphics are binary. Every chunk must be forwarded verbatim.
            output.write(bytes)
            output.flush()
            true
        } catch (error: IOException) {
            disconnect()
            false
        }
    }

    fun disconnect() = releaseSocket(dispose = false)

    fun dispose() = releaseSocket(dispose = true)

    private fun releaseSocket(dispose: Boolean) {
        val active = synchronized(lock) {
            if (dispose) disposed = true
            socket.also { socket = null }
        }
        closeSocket(active)
    }

    private fun closeSocket(socket: BluetoothSocket?) {
        try {
            socket?.close()
        } catch (_: IOException) {
            // The remote device may already have dropped the connection.
        }
    }

    private companion object {
        val SPP_UUID: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    }
}
