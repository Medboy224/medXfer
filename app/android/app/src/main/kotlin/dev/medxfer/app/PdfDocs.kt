package dev.medxfer.app

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

// The PDF reader (plan J8, WP-8.2, mockups 27 and 28 of 24 November 2026): Android's own
// renderer, nothing added to the APK. One thread per document: a PdfRenderer opens one page at
// a time and is not safe across threads. The pages come to Dart as RGBA pixels, drawn at the
// width asked; a region of a page (a zoomed-in part) is drawn alone, at the scale asked.
class PdfDocs(private val activity: Activity) {
    private class Doc(val fd: ParcelFileDescriptor, val renderer: PdfRenderer, val thread: ExecutorService)

    // Touched on the main thread only.
    private val docs = PdfDocLru<Doc>(MAX_OPEN_PDF_DOCS)
    private var next = 1

    private fun <T> on(thread: ExecutorService, work: () -> T, done: (T?, String?) -> Unit) {
        try {
            thread.execute {
                val (value, error) = try {
                    work() to null
                } catch (_: SecurityException) {
                    null to PROTECTED // a password: PdfRenderer does not take one
                } catch (_: OutOfMemoryError) {
                    null to "out_of_memory"
                } catch (e: Exception) {
                    null to (e.message ?: e.javaClass.simpleName)
                }
                activity.runOnUiThread { done(value, error) }
            }
        } catch (_: RejectedExecutionException) {
            activity.runOnUiThread { done(null, "closed") }
        }
    }

    /** Opens [path]: its id, and each page's size in points (width, height, width, height…). */
    fun open(path: String, done: (Map<String, Any>?, String?) -> Unit) {
        val thread = Executors.newSingleThreadExecutor()
        val openGen = docs.generation
        on(thread, {
            val fd = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
            val renderer = try {
                PdfRenderer(fd)
            } catch (t: Throwable) {
                runCatching { fd.close() }
                throw t
            }
            try {
                val sizes = IntArray(renderer.pageCount * 2)
                for (i in 0 until renderer.pageCount) {
                    renderer.openPage(i).use { page ->
                        sizes[i * 2] = page.width
                        sizes[i * 2 + 1] = page.height
                    }
                }
                Doc(fd, renderer, thread) to sizes
            } catch (t: Throwable) {
                runCatching { renderer.close() }
                runCatching { fd.close() }
                throw t
            }
        }) { value, error ->
            if (value == null) {
                thread.shutdown()
                done(null, error)
            } else {
                val id = next++
                val evicted = docs.put(id, value.first, openGen)
                for (old in evicted) closeDoc(old)
                if (openGen != docs.generation) {
                    done(null, "closed")
                } else {
                    done(mapOf("id" to id, "sizes" to value.second), null)
                }
            }
        }
    }

    /**
     * Page [index] drawn [width] px wide (its height by its proportions); or, given [left],
     * [top], [w], [h] in those pixels, only that region of it, [w] x [h] px. RGBA bytes.
     */
    fun render(id: Int, index: Int, width: Int, left: Int, top: Int, w: Int, h: Int, done: (Map<String, Any>?, String?) -> Unit) {
        val doc = docs.get(id) ?: return done(null, "closed")
        on(doc.thread, {
            if (index !in 0 until doc.renderer.pageCount) throw IllegalArgumentException("invalid_page")
            doc.renderer.openPage(index).use { page ->
                val (plan, planErr) = computePdfRenderPlan(page.width, page.height, width, w, h)
                if (plan == null) throw IllegalArgumentException(planErr ?: "invalid_dimensions")
                val bitmap = Bitmap.createBitmap(plan.outW, plan.outH, Bitmap.Config.ARGB_8888)
                try {
                    bitmap.eraseColor(Color.WHITE) // a page without a background shows white
                    val m = Matrix()
                    m.setScale(plan.scale, plan.scale)
                    if (plan.region) m.postTranslate(-left.toFloat(), -top.toFloat())
                    page.render(bitmap, null, m, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val byteCount = Math.multiplyExact(Math.multiplyExact(plan.outW, plan.outH), 4)
                    val pixels = ByteBuffer.allocate(byteCount)
                    bitmap.copyPixelsToBuffer(pixels)
                    mapOf("w" to plan.outW, "h" to plan.outH, "px" to pixels.array())
                } finally {
                    bitmap.recycle()
                }
            }
        }, done)
    }

    private fun closeDoc(doc: Doc) {
        try {
            doc.thread.execute {
                runCatching { doc.renderer.close() }
                runCatching { doc.fd.close() }
            }
        } catch (_: RejectedExecutionException) {
        }
        doc.thread.shutdown()
    }

    fun close(id: Int) {
        docs.remove(id)?.let { closeDoc(it) }
    }

    fun closeAll() {
        for (doc in docs.clearAll()) closeDoc(doc)
    }

    companion object {
        const val PROTECTED = "protected"
    }
}
