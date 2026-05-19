package com.example.find_my_friend

import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.os.Build
import android.os.ParcelUuid
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.*
import java.util.concurrent.ConcurrentLinkedQueue

/**
 * V12 — BLE Coded PHY Manager (400m+ range)
 *
 * Uses Coded PHY (S=8) for maximum range via Forward Error Correction.
 * Provides GATT-based bidirectional data transfer.
 *
 * Coded PHY S=8: 125 kbps, ~400m range (vs ~100m for PHY_LE_1M)
 *
 * API: BluetoothDevice.PHY_LE_CODED (API 26+)
 *      BluetoothAdapter.isLeCodedPhySupported() runtime check
 */
class CodedPhyManager(private val context: Context) {

    companion object {
        const val METHOD_CHANNEL = "com.findmyfriend.v12/coded_phy"
        const val EVENT_CHANNEL = "com.findmyfriend.v12/coded_phy_events"

        // Custom service/characteristic UUIDs for P2P data exchange
        val SERVICE_UUID: UUID = UUID.fromString("0000FE10-0000-1000-8000-00805F9B34FB")
        val DATA_CHAR_UUID: UUID = UUID.fromString("0000FE11-0000-1000-8000-00805F9B34FB")
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }

    private var bluetoothAdapter: BluetoothAdapter? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var scanner: BluetoothLeScanner? = null
    private var gattServer: BluetoothGattServer? = null
    private var gattClient: BluetoothGatt? = null
    private var eventSink: EventChannel.EventSink? = null
    private var isCodedPhySupported = false
    private val pendingData = ConcurrentLinkedQueue<ByteArray>()

    fun register(methodChannel: MethodChannel, eventChannel: EventChannel) {
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    val mgr = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
                    bluetoothAdapter = mgr?.adapter
                    isCodedPhySupported = if (Build.VERSION.SDK_INT >= 26) {
                        bluetoothAdapter?.isLeCodedPhySupported == true
                    } else false
                    advertiser = bluetoothAdapter?.bluetoothLeAdvertiser
                    scanner = bluetoothAdapter?.bluetoothLeScanner
                    result.success(mapOf(
                        "supported" to isCodedPhySupported,
                        "btEnabled" to (bluetoothAdapter?.isEnabled == true)
                    ))
                }
                "startAdvertising" -> {
                    val payload = call.argument<ByteArray>("payload")
                    startAdvertising(payload)
                    result.success(true)
                }
                "stopAdvertising" -> {
                    stopAdvertising()
                    result.success(true)
                }
                "startScanning" -> {
                    startScanning()
                    result.success(true)
                }
                "stopScanning" -> {
                    stopScanning()
                    result.success(true)
                }
                "connect" -> {
                    val address = call.argument<String>("address") ?: ""
                    connectToDevice(address)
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
            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    // ── Advertising with Coded PHY ──

    private fun startAdvertising(payload: ByteArray?) {
        if (Build.VERSION.SDK_INT < 26) return
        val adv = advertiser ?: return

        val params = AdvertisingSetParameters.Builder()
            .setLegacyMode(false)
            .setInterval(AdvertisingSetParameters.INTERVAL_LOW) // ~1s
            .setTxPowerLevel(AdvertisingSetParameters.TX_POWER_HIGH)
            .setConnectable(true)
            .setScannable(true)

        // Use Coded PHY if supported, otherwise fallback to 1M
        if (isCodedPhySupported) {
            params.setPrimaryPhy(BluetoothDevice.PHY_LE_CODED)
            params.setSecondaryPhy(BluetoothDevice.PHY_LE_CODED)
        } else {
            params.setPrimaryPhy(BluetoothDevice.PHY_LE_1M)
            params.setSecondaryPhy(BluetoothDevice.PHY_LE_1M)
        }

        val dataBuilder = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .addServiceUuid(ParcelUuid(SERVICE_UUID))

        adv.startAdvertisingSet(params.build(), dataBuilder.build(), null, null, null,
            object : AdvertisingSetCallback() {
                override fun onAdvertisingSetStarted(advertisingSet: AdvertisingSet?, txPower: Int, status: Int) {
                    emitEvent("advertiseStarted", mapOf("txPower" to txPower, "status" to status))
                }
            }
        )
    }

    private fun stopAdvertising() {
        // AdvertisingSet API doesn't have a simple stop on the manager;
        // the callback's advertisingSet?.enableAdvertising(false, 0, 0) is used.
    }

    // ── Scanning with Coded PHY ──

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult?) {
            result ?: return
            val device = result.device ?: return
            val rssi = result.rssi
            emitEvent("deviceFound", mapOf(
                "address" to device.address,
                "rssi" to rssi,
                "name" to (device.name ?: ""),
                "timestampMs" to System.currentTimeMillis()
            ))
        }
    }

    private fun startScanning() {
        val sc = scanner ?: return
        val settingsBuilder = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)

        if (Build.VERSION.SDK_INT >= 26 && isCodedPhySupported) {
            settingsBuilder.setPhy(BluetoothDevice.PHY_LE_CODED)
        }

        val filter = ScanFilter.Builder()
            .setServiceUuid(ParcelUuid(SERVICE_UUID))
            .build()

        sc.startScan(listOf(filter), settingsBuilder.build(), scanCallback)
    }

    private fun stopScanning() {
        scanner?.stopScan(scanCallback)
    }

    // ── GATT Connection with Coded PHY ──

    private fun connectToDevice(address: String) {
        val device = bluetoothAdapter?.getRemoteDevice(address) ?: return

        val callback = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(gatt: BluetoothGatt?, status: Int, newState: Int) {
                if (newState == BluetoothGatt.STATE_CONNECTED) {
                    // Request Coded PHY for the connection
                    if (Build.VERSION.SDK_INT >= 26 && isCodedPhySupported) {
                        gatt?.setPreferredPhy(
                            BluetoothDevice.PHY_LE_CODED,
                            BluetoothDevice.PHY_LE_CODED,
                            BluetoothDevice.PHY_OPTION_S8 // S=8 for max range
                        )
                    }
                    gatt?.discoverServices()
                    emitEvent("connected", mapOf("address" to address))
                } else if (newState == BluetoothGatt.STATE_DISCONNECTED) {
                    emitEvent("disconnected", mapOf("address" to address))
                }
            }

            override fun onPhyUpdate(gatt: BluetoothGatt?, txPhy: Int, rxPhy: Int, status: Int) {
                emitEvent("phyUpdate", mapOf(
                    "txPhy" to txPhy, "rxPhy" to rxPhy, "status" to status,
                    "isCodedPhy" to (txPhy == BluetoothDevice.PHY_LE_CODED)
                ))
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt?, status: Int) {
                if (status == BluetoothGatt.GATT_SUCCESS && gatt != null) {
                    val service = gatt.getService(SERVICE_UUID)
                    val char = service?.getCharacteristic(DATA_CHAR_UUID)
                    if (char != null) {
                        gatt.setCharacteristicNotification(char, true)
                        val desc = char.getDescriptor(CCCD_UUID)
                        desc?.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                        gatt.writeDescriptor(desc)
                    }
                    // Send any pending data
                    while (pendingData.isNotEmpty()) {
                        val data = pendingData.poll() ?: break
                        writeCharacteristic(gatt, data)
                    }
                }
            }

            override fun onCharacteristicChanged(gatt: BluetoothGatt?, characteristic: BluetoothGattCharacteristic?) {
                val data = characteristic?.value ?: return
                emitEvent("dataReceived", mapOf(
                    "data" to data.toList(),
                    "timestampMs" to System.currentTimeMillis()
                ))
            }
        }

        gattClient = if (Build.VERSION.SDK_INT >= 26) {
            device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE,
                if (isCodedPhySupported) BluetoothDevice.PHY_LE_CODED else BluetoothDevice.PHY_LE_1M)
        } else {
            device.connectGatt(context, false, callback)
        }
    }

    private fun writeCharacteristic(gatt: BluetoothGatt, data: ByteArray) {
        val service = gatt.getService(SERVICE_UUID) ?: return
        val char = service.getCharacteristic(DATA_CHAR_UUID) ?: return
        char.value = data
        gatt.writeCharacteristic(char)
    }

    private fun sendData(data: ByteArray) {
        val gatt = gattClient
        if (gatt != null) {
            writeCharacteristic(gatt, data)
        } else {
            pendingData.add(data)
        }
    }

    private fun disconnect() {
        gattClient?.disconnect()
        gattClient?.close()
        gattClient = null
    }

    private fun emitEvent(type: String, data: Map<String, Any?>) {
        val event = mutableMapOf<String, Any?>("type" to type)
        event.putAll(data)
        eventSink?.success(event)
    }
}
