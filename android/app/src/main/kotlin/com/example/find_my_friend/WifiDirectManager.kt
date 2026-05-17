package com.example.find_my_friend

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.wifi.p2p.*
import android.os.Build
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.*
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

/**
 * V12 — WiFi Direct Manager (2.4GHz forced)
 *
 * Forces GROUP_OWNER_BAND_2GHZ for maximum wall penetration.
 * 2.4GHz > 5GHz for indoor range (15-20dB less attenuation through walls).
 *
 * API: WifiP2pConfig.Builder().setGroupOperatingBand(GROUP_OWNER_BAND_2GHZ) — API 29+
 */
class WifiDirectManager(private val context: Context) {

    companion object {
        const val METHOD_CHANNEL = "com.findmyfriend.v12/wifi_direct"
        const val EVENT_CHANNEL = "com.findmyfriend.v12/wifi_direct_events"
        const val DATA_PORT = 8765
    }

    private var wifiP2pManager: WifiP2pManager? = null
    private var channel: WifiP2pManager.Channel? = null
    private var receiver: BroadcastReceiver? = null
    private var eventSink: EventChannel.EventSink? = null
    private var serverSocket: ServerSocket? = null
    private var clientSocket: Socket? = null
    private var isGroupOwner = false
    private var groupOwnerAddress: String? = null

    fun register(methodChannel: MethodChannel, eventChannel: EventChannel) {
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    initialize()
                    result.success(true)
                }
                "createGroup" -> {
                    createGroup()
                    result.success(true)
                }
                "discoverPeers" -> {
                    discoverPeers()
                    result.success(true)
                }
                "connect" -> {
                    val address = call.argument<String>("address") ?: ""
                    connectToPeer(address)
                    result.success(true)
                }
                "sendData" -> {
                    val data = call.argument<ByteArray>("data")
                    if (data != null) sendData(data)
                    result.success(true)
                }
                "disconnect" -> {
                    disconnect()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }
            override fun onCancel(arguments: Any?) { eventSink = null }
        })
    }

    private fun initialize() {
        wifiP2pManager = context.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
        channel = wifiP2pManager?.initialize(context, context.mainLooper, null)

        // Register broadcast receiver for P2P events
        val intentFilter = IntentFilter().apply {
            addAction(WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION)
            addAction(WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION)
            addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
            addAction(WifiP2pManager.WIFI_P2P_THIS_DEVICE_CHANGED_ACTION)
        }

        receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                when (intent?.action) {
                    WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION -> {
                        wifiP2pManager?.requestPeers(channel) { peers ->
                            val peerList = peers.deviceList.map { d ->
                                mapOf("name" to d.deviceName, "address" to d.deviceAddress)
                            }
                            emitEvent("peersChanged", mapOf("peers" to peerList))
                        }
                    }
                    WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION -> {
                        wifiP2pManager?.requestConnectionInfo(channel) { info ->
                            if (info.groupFormed) {
                                isGroupOwner = info.isGroupOwner
                                groupOwnerAddress = info.groupOwnerAddress?.hostAddress
                                emitEvent("connected", mapOf(
                                    "isGroupOwner" to isGroupOwner,
                                    "groupOwnerAddress" to groupOwnerAddress
                                ))
                                // Start socket communication
                                if (isGroupOwner) startServer() else startClient()
                            }
                        }
                    }
                }
            }
        }
        context.registerReceiver(receiver, intentFilter)
    }

    private fun createGroup() {
        val ch = channel ?: return
        val mgr = wifiP2pManager ?: return

        if (Build.VERSION.SDK_INT >= 29) {
            // Force 2.4GHz band for maximum wall penetration
            val config = WifiP2pConfig.Builder()
                .setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_2GHZ)
                .build()
            mgr.createGroup(ch, config, object : WifiP2pManager.ActionListener {
                override fun onSuccess() { emitEvent("groupCreated", mapOf("band" to "2.4GHz")) }
                override fun onFailure(reason: Int) {
                    // Fallback to auto band
                    mgr.createGroup(ch, null, object : WifiP2pManager.ActionListener {
                        override fun onSuccess() { emitEvent("groupCreated", mapOf("band" to "auto")) }
                        override fun onFailure(r: Int) { emitEvent("error", mapOf("reason" to r)) }
                    })
                }
            })
        } else {
            mgr.createGroup(ch, object : WifiP2pManager.ActionListener {
                override fun onSuccess() { emitEvent("groupCreated", mapOf("band" to "auto")) }
                override fun onFailure(reason: Int) { emitEvent("error", mapOf("reason" to reason)) }
            })
        }
    }

    private fun discoverPeers() {
        wifiP2pManager?.discoverPeers(channel, null)
    }

    private fun connectToPeer(address: String) {
        val config = WifiP2pConfig().apply { deviceAddress = address }
        wifiP2pManager?.connect(channel, config, null)
    }

    // ── Socket-based data transfer ──

    private fun startServer() {
        thread(isDaemon = true) {
            try {
                serverSocket = ServerSocket(DATA_PORT)
                val client = serverSocket?.accept() ?: return@thread
                listenOnSocket(client)
            } catch (e: Exception) {
                emitEvent("error", mapOf("message" to (e.message ?: "Server error")))
            }
        }
    }

    private fun startClient() {
        thread(isDaemon = true) {
            try {
                val addr = groupOwnerAddress ?: return@thread
                val socket = Socket()
                socket.connect(InetSocketAddress(addr, DATA_PORT), 5000)
                clientSocket = socket
                listenOnSocket(socket)
            } catch (e: Exception) {
                emitEvent("error", mapOf("message" to (e.message ?: "Client error")))
            }
        }
    }

    private fun listenOnSocket(socket: Socket) {
        val input = DataInputStream(BufferedInputStream(socket.inputStream))
        try {
            while (!socket.isClosed) {
                val len = input.readInt()
                if (len in 1..65536) {
                    val data = ByteArray(len)
                    input.readFully(data)
                    emitEvent("dataReceived", mapOf(
                        "data" to data.toList(),
                        "timestampMs" to System.currentTimeMillis()
                    ))
                }
            }
        } catch (_: Exception) { /* Connection closed */ }
    }

    fun sendData(data: ByteArray) {
        thread {
            try {
                val socket = clientSocket ?: serverSocket?.let { return@thread }
                val output = DataOutputStream(BufferedOutputStream(socket?.outputStream ?: return@thread))
                output.writeInt(data.size)
                output.write(data)
                output.flush()
            } catch (_: Exception) { }
        }
    }

    private fun disconnect() {
        serverSocket?.close(); serverSocket = null
        clientSocket?.close(); clientSocket = null
        wifiP2pManager?.removeGroup(channel, null)
    }

    fun cleanup() {
        disconnect()
        try { context.unregisterReceiver(receiver) } catch (_: Exception) {}
    }

    private fun emitEvent(type: String, data: Map<String, Any?>) {
        val event = mutableMapOf<String, Any?>("type" to type)
        event.putAll(data)
        eventSink?.success(event)
    }
}
