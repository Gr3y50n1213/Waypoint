package org.waypoint.core

import android.content.Context
import android.view.View
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.StandardMessageCodec
import java.util.concurrent.Executors

/**
 * Reads QR codes with the phone's camera, for adding a device (docs/api/account-protocol.md).
 *
 * The camera runs only while the view is on screen. Frames are decoded in memory with the
 * open-source ZXing reader; nothing is saved or sent, and no Google service is involved.
 */
class QrScannerFactory(
    private val owner: LifecycleOwner,
    private val events: QrScannerEvents,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        QrScannerView(context, owner, events)
}

/** Carries each code read by the camera to Flutter. */
class QrScannerEvents : EventChannel.StreamHandler {
    @Volatile
    private var sink: EventChannel.EventSink? = null
    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    fun send(text: String) {
        main.post { sink?.success(text) }
    }
}

private class QrScannerView(
    context: Context,
    private val owner: LifecycleOwner,
    private val events: QrScannerEvents,
) : PlatformView {
    private val preview = PreviewView(context).apply {
        scaleType = PreviewView.ScaleType.FILL_CENTER
        // A TextureView, not a SurfaceView: Flutter can then clip it to the rounded frame. With a
        // SurfaceView the camera picture is drawn over the whole screen (seen on the tablet).
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
    }
    private val analysisExecutor = Executors.newSingleThreadExecutor()
    private var provider: ProcessCameraProvider? = null
    private val reader = MultiFormatReader().apply {
        setHints(
            mapOf(
                DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                DecodeHintType.TRY_HARDER to true,
            ),
        )
    }

    /** The last code sent and when, so a code held in front of the camera is sent once, not per frame. */
    private var lastText = ""
    private var lastAtMs = 0L

    init {
        val future = ProcessCameraProvider.getInstance(context)
        future.addListener({
            val p = future.get()
            provider = p
            val previewUseCase = Preview.Builder().build().also {
                it.surfaceProvider = preview.surfaceProvider
            }
            val analysis = ImageAnalysis.Builder()
                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                .build()
                .also { it.setAnalyzer(analysisExecutor, ::decode) }
            p.unbindAll()
            p.bindToLifecycle(owner, CameraSelector.DEFAULT_BACK_CAMERA, previewUseCase, analysis)
        }, ContextCompat.getMainExecutor(context))
    }

    private fun decode(image: ImageProxy) {
        try {
            val plane = image.planes[0]
            val data = ByteArray(plane.buffer.remaining()).also { plane.buffer.get(it) }
            val source = PlanarYUVLuminanceSource(
                data, plane.rowStride, image.height, 0, 0, image.width, image.height, false,
            )
            val result = reader.decodeWithState(BinaryBitmap(HybridBinarizer(source)))
            val now = System.currentTimeMillis()
            if (result.text != lastText || now - lastAtMs > 3_000) {
                lastText = result.text
                lastAtMs = now
                events.send(result.text)
            }
        } catch (_: NotFoundException) {
            // No code in this frame: the normal case.
        } finally {
            reader.reset()
            image.close()
        }
    }

    override fun getView(): View = preview

    override fun dispose() {
        provider?.unbindAll()
        analysisExecutor.shutdown()
    }
}
