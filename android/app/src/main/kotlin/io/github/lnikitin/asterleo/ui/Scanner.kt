package io.github.lnikitin.asterleo.ui

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.viewinterop.AndroidView
import com.google.zxing.BinaryBitmap
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader

/** The picture of the camera; [found] gets the text of every QR code in it. */
@Composable
fun Scanner(found: (String) -> Unit, modifier: Modifier = Modifier) {
    val latest = rememberUpdatedState(found)
    val upright = LocalConfiguration.current.run { screenHeightDp >= screenWidthDp }
    AndroidView({ context -> CameraView(context) { latest.value(it) } }, modifier.aspectRatio(if (upright) 3f / 4 else 4f / 3), onRelease = CameraView::close)
}

/** The app has the permission to use the camera when this view is made. */
@SuppressLint("ViewConstructor", "MissingPermission")
private class CameraView(context: Context, private val found: (String) -> Unit) : SurfaceView(context), SurfaceHolder.Callback {
    private val manager = context.getSystemService(CameraManager::class.java)
    private val thread = HandlerThread("camera").apply { start() }
    private val handler = Handler(thread.looper)
    private val reader: ImageReader
    private val id: String
    private var camera: CameraDevice? = null
    private var closed = false

    init {
        val all = manager.cameraIdList
        id = all.firstOrNull { manager.getCameraCharacteristics(it)[CameraCharacteristics.LENS_FACING] == CameraCharacteristics.LENS_FACING_BACK } ?: all.firstOrNull().orEmpty()
        val sizes = if (id.isEmpty()) emptyList() else manager.getCameraCharacteristics(id)[CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP]!!.getOutputSizes(ImageFormat.YUV_420_888).toList()
        val size = sizes.filter { it.width * 3 == it.height * 4 }.minByOrNull { kotlin.math.abs(it.width - 1280) }
        reader = ImageReader.newInstance(size?.width ?: 640, size?.height ?: 480, ImageFormat.YUV_420_888, 2)
        reader.setOnImageAvailableListener({ r -> r.acquireLatestImage()?.use { read(it) } }, handler)
        holder.setFixedSize(reader.width, reader.height)
        holder.addCallback(this)
    }

    private fun read(image: android.media.Image) {
        val plane = image.planes[0]
        val bytes = ByteArray(plane.buffer.remaining()).also(plane.buffer::get)
        val width = plane.rowStride
        if (bytes.size < width * (image.height - 1) + image.width) return
        val full = if (bytes.size < width * image.height) bytes.copyOf(width * image.height) else bytes
        val source = PlanarYUVLuminanceSource(full, width, image.height, 0, 0, image.width, image.height, false)
        val text = try { QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source))).text } catch (_: ReaderException) { return }
        post { if (!closed) found(text) }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {}

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        // It comes for the first time before the size of the picture has been set.
        if (closed || camera != null || id.isEmpty() || width != reader.width) return
        manager.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(device: CameraDevice) {
                if (closed) return device.close()
                camera = device
                val surfaces = listOf(holder.surface, reader.surface)
                @Suppress("DEPRECATION") // the new way needs Android 9
                device.createCaptureSession(surfaces, object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        val request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                        surfaces.forEach(request::addTarget)
                        request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                        runCatching { session.setRepeatingRequest(request.build(), null, handler) }
                    }
                    override fun onConfigureFailed(session: CameraCaptureSession) {}
                }, handler)
            }
            override fun onDisconnected(device: CameraDevice) = device.close()
            override fun onError(device: CameraDevice, error: Int) = device.close()
        }, handler)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        camera?.close()
        camera = null
    }

    fun close() {
        closed = true
        camera?.close()
        camera = null
        reader.close()
        thread.quitSafely()
    }
}
