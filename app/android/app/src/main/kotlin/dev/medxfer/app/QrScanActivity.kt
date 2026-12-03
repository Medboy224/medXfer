package dev.medxfer.app

import android.Manifest
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.animation.PathInterpolator
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import io.flutter.FlutterInjector
import java.text.DecimalFormatSymbols
import java.util.concurrent.Executors

// Reading the QR code of another device (lib/platform/native_qr_scanner.dart): the app's own
// camera screen, CameraX at 1080p, the whole picture read by zxing-cpp (Apache 2.0; decision C8 of
// the J6c plan, #227). It closes on the first medXfer link read; any other QR code is not ours.
// Drawn as screen 6 of the V4 mockups, with the texts and colors the Dart gives (#442).
// Pinched: zoom, as the 1×, 2× and 3× buttons do, gradually; touched: focus there. While nothing
// reads, focus and exposure are asked again on the centre every 2 s: a camera pointed elsewhere
// first kept what it had set there, and misread the code.
class QrScanActivity : ComponentActivity() {
    private lateinit var preview: PreviewView
    private lateinit var look: Look
    private val reading = Executors.newSingleThreadExecutor()
    private val decoder: QrDecoder = ZxingCppDecoder()
    private val main = Handler(Looper.getMainLooper())
    private val started = SystemClock.elapsedRealtime()
    private var pictures = 0
    private var decodeMs = 0L
    private var log = false
    @Volatile private var done = false
    private var camera: Camera? = null
    private val zoomButtons = linkedMapOf<Float, TextView>()
    private val decimal = DecimalFormatSymbols.getInstance().decimalSeparator

    // The ratio last asked of the camera, and the button whose move runs.
    private var zoomShown = 1f
    private var zoomMoving: Float? = null
    private var zoomMove: ValueAnimator? = null
    private var sweep: ValueAnimator? = null

    private val refocus = object : Runnable {
        override fun run() {
            if (done) return
            focusAt(preview.width / 2f, preview.height / 2f)
            main.postDelayed(this, 2000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        log = intent.getBooleanExtra("log", false)
        look = Look(intent)
        preview = PreviewView(this).apply {
            scaleType = PreviewView.ScaleType.FILL_CENTER
            setBackgroundColor(VIEWFINDER)
        }
        window.setBackgroundDrawable(ColorDrawable(look.background))
        setContentView(layout())
        edgeToEdge()
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) start()
        else requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_REQUEST)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) start() else finish()
    }

    private fun dp(v: Number) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics)
    private fun px(v: Number) = dp(v).toInt()

    // The screen behind the system bars, its content kept out of them; their icons dark on the
    // light theme.
    @Suppress("DEPRECATION")
    private fun edgeToEdge() {
        window.setDecorFitsSystemWindows(false)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        val lightBars = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        window.insetsController?.setSystemBarsAppearance(if (look.light) lightBars else 0, lightBars)
    }

    /** Archivo, the app's type (assets/fonts/Archivo.ttf, a variable font), else the system's. */
    private fun archivo(weight: Int, width: Int = 100): Typeface = faces.getOrPut(weight to width) {
        val key = runCatching { FlutterInjector.instance().flutterLoader().getLookupKeyForAsset("assets/fonts/Archivo.ttf") }.getOrNull()
        val font = key?.let {
            runCatching { Typeface.Builder(assets, it).setFontVariationSettings("'wght' $weight, 'wdth' $width").build() }.getOrNull()
        }
        font ?: Typeface.create(Typeface.DEFAULT, weight, false)
    }

    private val faces = mutableMapOf<Pair<Int, Int>, Typeface>()

    private fun text(value: String, sp: Float, color: Int, face: Typeface) = TextView(this).apply {
        text = value
        textSize = sp
        setTextColor(color)
        typeface = face
    }

    private fun rounded(color: Int, radius: Number) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius)
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun layout(): View {
        val back = ImageButton(this).apply {
            setImageResource(R.drawable.scan_back)
            imageTintList = ColorStateList.valueOf(look.text)
            setPadding(px(12), px(12), px(12), px(12))
            background = rounded(Color.TRANSPARENT, 14)
            contentDescription = look.back
            setOnClickListener { finish() }
        }
        val title = text(look.title, 21f, look.text, archivo(800, 125)).apply { letterSpacing = -0.01f }
        val header = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(px(6), px(10), px(16), px(6))
            addView(back, LinearLayout.LayoutParams(px(48), px(48)).apply { marginEnd = px(4) })
            addView(title)
        }

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(look.background)
            addView(header)
        }
        look.tabPin?.let { root.addView(tabs(it), LinearLayout.LayoutParams(-1, -2).apply { setMargins(px(12), px(8), px(12), 0) }) }

        fun note(value: String, sp: Float, color: Int, max: Int) = text(value, sp, color, archivo(400)).apply {
            gravity = Gravity.CENTER
            maxWidth = px(max)
            setLineSpacing(0f, 1.3f)
        }
        root.addView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(px(12), px(14), px(12), px(20))
            addView(viewfinder(), LinearLayout.LayoutParams(-1, 0, 1f))
            addView(note(look.body, 15f, look.text, 330), LinearLayout.LayoutParams(-2, -2).apply { topMargin = px(18) })
            addView(note(look.hint, 13f, look.muted, 320), LinearLayout.LayoutParams(-2, -2).apply { topMargin = px(8) })
        }, LinearLayout.LayoutParams(-1, 0, 1f))

        root.setOnApplyWindowInsetsListener { v, insets ->
            val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        return root
    }

    // « Scanner un QR | Taper un PIN »: the second closes the camera for the PIN window.
    private fun tabs(pinLabel: String): View {
        val face = archivo(800)
        fun tab(label: String, on: Boolean) = text(label, 14f, if (on) look.onStrong else look.text, face).apply {
            gravity = Gravity.CENTER
            minHeight = px(44)
            isSelected = on
            background = rounded(if (on) look.strong else Color.TRANSPARENT, 12)
        }
        val scan = tab(look.tabScan, true)
        val pin = tab(pinLabel, false).apply {
            setOnClickListener {
                if (done) return@setOnClickListener
                done = true
                setResult(RESULT_OK, Intent().putExtra("pin", true))
                finish()
            }
        }
        return LinearLayout(this).apply {
            setPadding(px(4), px(4), px(4), px(4))
            background = rounded(look.section, 16)
            addView(scan, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = px(4) })
            addView(pin, LinearLayout.LayoutParams(0, -2, 1f))
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun viewfinder(): View {
        val band = dp(BAND_DP)
        val sight = Sight(this, look, band, dp(1))
        val aim = text(look.aim, 14f, Color.WHITE, archivo(700)).apply {
            gravity = Gravity.CENTER
            setShadowLayer(dp(4), 0f, dp(1), 0xCC000000.toInt())
        }

        val face = archivo(800)
        val zooms = LinearLayout(this).apply {
            gravity = Gravity.CENTER
            setPadding(px(4), px(4), px(4), px(4))
            background = rounded(ZOOM_GROUND, 24)
            visibility = View.GONE // shown once the camera says its zoom range
        }
        for (z in ZOOMS) {
            val b = text("${z.toInt()}×", 14f, Color.WHITE, face).apply {
                gravity = Gravity.CENTER
                fontFeatureSettings = "tnum"
                background = rounded(Color.TRANSPARENT, 20)
                setOnClickListener { zoomTo(z) }
            }
            zoomButtons[z] = b
            zooms.addView(b, LinearLayout.LayoutParams(px(56), px(44)))
        }
        paintZoom()

        val pinch = ScaleGestureDetector(this, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScaleBegin(d: ScaleGestureDetector): Boolean {
                zoomMove?.cancel()
                return true
            }

            override fun onScale(d: ScaleGestureDetector): Boolean {
                setZoom(zoomShown * d.scaleFactor)
                return true
            }

            override fun onScaleEnd(d: ScaleGestureDetector) = focusAt(preview.width / 2f, preview.height / 2f)
        })
        preview.setOnTouchListener { _, event ->
            pinch.onTouchEvent(event)
            if (event.action == MotionEvent.ACTION_UP && !pinch.isInProgress) focusAt(event.x, event.y)
            true
        }

        // The scan line sweeps the square, unless the system turned animations off.
        if (ValueAnimator.areAnimatorsEnabled()) {
            sweep = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 2000
                repeatMode = ValueAnimator.REVERSE
                repeatCount = ValueAnimator.INFINITE
                interpolator = PathInterpolator(0.42f, 0f, 0.58f, 1f)
                addUpdateListener { sight.line = it.animatedValue as Float }
                start()
            }
        }

        return Viewfinder(this).apply {
            addView(preview, FrameLayout.LayoutParams(-1, -1))
            addView(sight, FrameLayout.LayoutParams(-1, -1))
            addView(zooms, FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply { bottomMargin = px(50) })
            addView(aim, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply {
                bottomMargin = px(18)
                leftMargin = px(16)
                rightMargin = px(16)
            })
        }
    }

    private fun start() {
        val future = ProcessCameraProvider.getInstance(this)
        future.addListener({
            if (isFinishing || isDestroyed || done) return@addListener
            try {
                val provider = future.get()
                val choice = selectQrCamera(
                    runCatching { provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) }.getOrDefault(false),
                    runCatching { provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) }.getOrDefault(false),
                )
                val selector = when (choice) {
                    CameraChoice.BACK -> CameraSelector.DEFAULT_BACK_CAMERA
                    CameraChoice.FRONT -> CameraSelector.DEFAULT_FRONT_CAMERA
                    CameraChoice.NONE -> {
                        finish()
                        return@addListener
                    }
                }
                val shown = Preview.Builder().build().also { it.surfaceProvider = preview.surfaceProvider }
                val size = ResolutionSelector.Builder()
                    .setResolutionStrategy(ResolutionStrategy(Size(1920, 1080), ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                    .build()
                val analysis = ImageAnalysis.Builder()
                    .setResolutionSelector(size)
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build()
                analysis.setAnalyzer(reading) { image -> read(image) }
                provider.unbindAll()
                val c = provider.bindToLifecycle(this, selector, shown, analysis)
                camera = c
                val zoom = c.cameraInfo.zoomState.value
                if (zoom != null) {
                    zoomShown = zoom.zoomRatio
                    for ((z, b) in zoomButtons) b.visibility = if (z <= zoom.maxZoomRatio) View.VISIBLE else View.GONE
                    (zoomButtons.values.first().parent as View).visibility = if (zoom.maxZoomRatio >= 2f) View.VISIBLE else View.GONE
                    paintZoom()
                }
                main.postDelayed(refocus, 2000)
            } catch (_: Exception) {
                finish()
            }
        }, mainExecutor)
    }

    private fun read(image: ImageProxy) {
        image.use {
            if (done) return
            pictures++
            val t = SystemClock.elapsedRealtime()
            val text = runCatching { decoder.decode(image) }.getOrNull()
            decodeMs += SystemClock.elapsedRealtime() - t
            if (text == null || !text.startsWith("medxfer://") || done) return
            done = true
            if (log) Log.i(TAG, "scan: read in ${SystemClock.elapsedRealtime() - started} ms, $pictures pictures, ${decodeMs / pictures} ms each")
            runOnUiThread {
                setResult(RESULT_OK, Intent().putExtra("text", text))
                finish()
            }
        }
    }

    private fun focusAt(x: Float, y: Float) {
        val c = camera ?: return
        if (preview.width <= 0 || preview.height <= 0) return
        val point = preview.meteringPointFactory.createPoint(x, y)
        runCatching { c.cameraControl.startFocusAndMetering(FocusMeteringAction.Builder(point).build()) }
    }

    // A button moves the ratio there gradually (ScanZoom.kt), then focuses on the centre.
    private fun zoomTo(preset: Float) {
        val state = camera?.cameraInfo?.zoomState?.value ?: return
        val to = preset.coerceIn(state.minZoomRatio, state.maxZoomRatio)
        val from = zoomShown
        zoomMove?.cancel()
        zoomMoving = preset
        paintZoom()
        var canceled = false
        zoomMove = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = zoomMillis(from, to)
            interpolator = PathInterpolator(0.22f, 0.25f, 0f, 1f)
            addUpdateListener { setZoom(zoomAlong(from, to, it.animatedValue as Float)) }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationCancel(animation: Animator) {
                    canceled = true
                }

                override fun onAnimationEnd(animation: Animator) {
                    if (zoomMove === animation) zoomMove = null
                    if (canceled) return
                    zoomMoving = null
                    paintZoom()
                    focusAt(preview.width / 2f, preview.height / 2f)
                }
            })
            start()
        }
    }

    private fun setZoom(ratio: Float) {
        val c = camera ?: return
        val state = c.cameraInfo.zoomState.value ?: return
        val z = ratio.coerceIn(state.minZoomRatio, state.maxZoomRatio)
        runCatching { c.cameraControl.setZoomRatio(z) }
        zoomShown = z
        paintZoom()
    }

    // The button that shows the ratio takes the accent; the others stay light on the dark band.
    // A button's move keeps the labels still; a pinch shows its ratio on the button below it.
    private fun paintZoom() {
        val shown = zoomButtonFor(zoomShown, zoomButtons.keys.filter { zoomButtons[it]?.visibility != View.GONE }, zoomMoving)
        for ((z, b) in zoomButtons) {
            val on = z == shown
            b.text = zoomLabel(if (on && zoomMoving == null) zoomShown else z, z, decimal)
            b.setTextColor(if (on) look.onBright else Color.WHITE)
            (b.background as? GradientDrawable)?.setColor(if (on) look.bright else Color.TRANSPARENT)
            b.isSelected = on
            b.contentDescription = "${look.zoom} ${b.text}"
        }
    }

    override fun onDestroy() {
        main.removeCallbacks(refocus)
        zoomMove?.cancel()
        sweep?.cancel()
        if (log && !done) Log.i(TAG, "scan: left unread after ${SystemClock.elapsedRealtime() - started} ms, $pictures pictures")
        done = true
        camera = null
        reading.shutdown()
        super.onDestroy()
    }

    companion object {
        const val TAG = "medxfer-scan"
        private const val CAMERA_REQUEST = 1

        /** The texts the Dart gives (native_qr_scanner.dart), each an extra of the same name. */
        val TEXTS = listOf("title", "back", "tabScan", "tabPin", "aim", "body", "hint", "zoom")

        private val ZOOMS = listOf(1f, 2f, 3f)
        private const val VIEWFINDER = 0xFF050605.toInt()
        private const val ZOOM_GROUND = 0x8C000000.toInt()

        // The bottom of the viewfinder kept for the zoom buttons and the aim, under the square.
        private const val BAND_DP = 104
    }
}

/** What the Dart gave: the texts in the app's language, the colors of the user's theme. */
private class Look(private val intent: Intent) {
    private fun s(key: String) = intent.getStringExtra(key) ?: ""
    private fun c(key: String, dark: Long) = intent.getIntExtra("color.$key", dark.toInt())

    val light = intent.getBooleanExtra("light", false)
    val title = s("title")
    val back = s("back")
    val tabScan = s("tabScan")
    val tabPin: String? = intent.getStringExtra("tabPin")
    val aim = s("aim")
    val body = s("body")
    val hint = s("hint")
    val zoom = s("zoom")

    // Defaults: the dark theme with the volt accent (lib/theme.dart).
    val background = c("background", 0xFF0D0F0E)
    val section = c("section", 0xFF242826)
    val text = c("text", 0xFFF3F5F0)
    val muted = c("muted", 0xFFA7AEA6)
    val strong = c("strong", 0xFFC5F03A)
    val onStrong = c("onStrong", 0xFF0D0F0E)
    val bright = c("bright", 0xFFC5F03A)
    val onBright = c("onBright", 0xFF0D0F0E)
}

/** Measures its height at 1.2 times its width (the mockup's 366 × 440), within what it is given. */
private class Viewfinder(context: Context) : FrameLayout(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val wanted = (w * 1.2f).toInt()
        val h = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) wanted else minOf(wanted, MeasureSpec.getSize(heightMeasureSpec))
        super.onMeasure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
    }
}

/**
 * Drawn over the camera: a shade under the zoom buttons and the aim, for them to read on a light
 * picture; the rounded corners of the card (the page's color outside them, which a SurfaceView
 * preview cannot be clipped to); the four corners of the square to aim with; and the scan line at
 * [line] (0 its top, 1 its bottom), inside the square, in the accent's bright shade.
 */
private class Sight(context: Context, private val look: Look, private val band: Float, private val dp: Float) : View(context) {
    var line = 0.5f
        set(value) {
            field = value
            invalidate()
        }

    private val mask = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = look.background }
    private val corners = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 5 * dp
        color = look.bright
    }
    private val sweep = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = look.bright }
    private val shade = Paint()
    private val shaded = RectF()
    private val outside = Path()
    private val square = RectF()
    private val path = Path()

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        outside.reset()
        outside.fillType = Path.FillType.EVEN_ODD
        outside.addRect(0f, 0f, w.toFloat(), h.toFloat(), Path.Direction.CW)
        outside.addRoundRect(0f, 0f, w.toFloat(), h.toFloat(), 26 * dp, 26 * dp, Path.Direction.CW)
        val above = h - band
        shaded.set(0f, above - 24 * dp, w.toFloat(), h.toFloat())
        shade.shader = LinearGradient(0f, shaded.top, 0f, shaded.bottom, 0x00000000, 0xB3000000.toInt(), Shader.TileMode.CLAMP)
        val side = minOf(w * 0.68f, above - 32 * dp).coerceAtLeast(0f)
        val x0 = (w - side) / 2
        val y0 = (above - side) / 2 + 8 * dp
        square.set(x0, y0, x0 + side, y0 + side)
        val arm = side * 0.21f
        val r = minOf(14 * dp, arm / 2)
        path.reset()
        with(square) {
            path.moveTo(left, top + arm); path.lineTo(left, top + r); path.quadTo(left, top, left + r, top); path.lineTo(left + arm, top)
            path.moveTo(right - arm, top); path.lineTo(right - r, top); path.quadTo(right, top, right, top + r); path.lineTo(right, top + arm)
            path.moveTo(right, bottom - arm); path.lineTo(right, bottom - r); path.quadTo(right, bottom, right - r, bottom); path.lineTo(right - arm, bottom)
            path.moveTo(left + arm, bottom); path.lineTo(left + r, bottom); path.quadTo(left, bottom, left, bottom - r); path.lineTo(left, bottom - arm)
        }
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawRect(shaded, shade)
        canvas.drawPath(outside, mask)
        canvas.drawPath(path, corners)
        if (square.height() <= 24 * dp) return
        val y = square.top + 12 * dp + (square.height() - 24 * dp) * line
        canvas.drawRoundRect(square.left + 16 * dp, y - 1.5f * dp, square.right - 16 * dp, y + 1.5f * dp, 1.5f * dp, 1.5f * dp, sweep)
    }
}

/** A QR reader of camera pictures: the text of the first code found, or null. Another library
 *  would be another implementation, the screen unchanged. */
interface QrDecoder {
    fun decode(image: ImageProxy): String?
}

/** zxing-cpp's reader (Apache 2.0), its own Android library. In flutter_zxing, the same reader
 *  misread codes for up to a minute; on this screen's pictures it reads in 0.4 to 1 s, near and
 *  far, as fast as ML Kit (measured as a yardstick only), and read all the pictures BoofCV read on
 *  136 replayed ones (the camera's pipeline was at fault, #227). */
class ZxingCppDecoder : QrDecoder {
    private val reader = zxingcpp.BarcodeReader(
        zxingcpp.BarcodeReader.Options(
            formats = setOf(zxingcpp.BarcodeReader.Format.QR_CODE),
            tryHarder = true,
            tryRotate = true,
            tryDownscale = true,
        ),
    )

    override fun decode(image: ImageProxy): String? = reader.read(image).firstOrNull { it.text != null }?.text
}
