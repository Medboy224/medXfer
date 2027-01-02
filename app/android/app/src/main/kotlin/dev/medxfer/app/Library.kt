package dev.medxfer.app

import android.app.Activity
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Point
import android.graphics.drawable.BitmapDrawable
import android.graphics.pdf.PdfRenderer
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

// What the phone holds, for the explorer by categories (WP-B.9 of the J6b plan): the apps
// launched from the home screen, the media of MediaStore, the files of the storage. Everything
// slow runs on a thread of its own; the answers come back on the main thread.
class Library(private val activity: Activity) {
    // Thumbnails decode on several cores at once; the Dart side keeps at most a few asked (8, of
    // which 4 sharp ones). Fast thumbnails stay on their own pool so heavy decodes never stall them.
    private val worker = Executors.newFixedThreadPool(6)
    private val thumbWorker = Executors.newFixedThreadPool(minOf(8, maxOf(4, Runtime.getRuntime().availableProcessors())))

    private fun <T> later(work: () -> T, done: (T?, String?) -> Unit) = laterOn(worker, work, done)

    private fun <T> laterOn(pool: ExecutorService, work: () -> T, done: (T?, String?) -> Unit) {
        try {
            pool.execute {
                val (value, error) = try {
                    work() to null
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

    private var observer: ContentObserver? = null
    @Volatile private var onChanged: (() -> Unit)? = null
    private val appsCacheFile by lazy { File(activity.cacheDir, "apps-v1.tsv") }
    private val appIconDir by lazy { File(activity.cacheDir, "app-icons").apply { mkdirs() } }
    private val appIconWrites = java.util.concurrent.atomic.AtomicInteger(0)
    private val appStamps = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val coldAppsServed = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile private var freshAppsReady: List<CachedApp>? = null

    /**
     * The device's content changed (a photo taken, a file added, one deleted): [changed] tells
     * Dart, which reads its lists again (real test of 22 November 2026: a screenshot showed only
     * once the app restarted). Changes in a row (a file written, then indexed) make one call,
     * 1 s after the last.
     */
    fun watch(changed: () -> Unit) {
        onChanged = changed
        if (observer != null) return
        val handler = Handler(Looper.getMainLooper())
        val fire = Runnable { changed() }
        val o = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) {
                handler.removeCallbacks(fire)
                handler.postDelayed(fire, 1000)
            }
        }
        for (uri in listOf(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, MediaStore.Files.getContentUri("external"),
        )) {
            activity.contentResolver.registerContentObserver(uri, true, o)
        }
        observer = o
    }

    fun unwatch() {
        onChanged = null
        observer?.let { activity.contentResolver.unregisterContentObserver(it) }
        observer = null
    }

    /**
     * Launcher apps (using <queries>, no QUERY_ALL_PACKAGES). On cold start, serves the disk
     * cache immediately and runs a silent background scan to notify Dart if anything changed (#458).
     */
    fun apps(done: (List<Map<String, Any>>?, String?) -> Unit) = laterOn(thumbWorker, {
        val ready = freshAppsReady
        if (ready != null) {
            freshAppsReady = null
            updateAppStamps(ready)
            return@laterOn ready.map { it.toChannelMap() }
        }
        if (coldAppsServed.compareAndSet(false, true)) {
            val cached = readAppCache(appsCacheFile)
            if (!cached.isNullOrEmpty()) {
                updateAppStamps(cached)
                later({
                    val fresh = scanAppsFresh()
                    writeAppCache(appsCacheFile, fresh)
                    updateAppStamps(fresh)
                    if (!sameAppCache(fresh, cached)) {
                        freshAppsReady = fresh
                        activity.runOnUiThread { onChanged?.invoke() }
                    }
                }) { _, _ -> }
                return@laterOn cached.map { it.toChannelMap() }
            }
        }
        val fresh = scanAppsFresh()
        updateAppStamps(fresh)
        writeAppCache(appsCacheFile, fresh)
        fresh.map { it.toChannelMap() }
    }, done)

    /** Metadata of this running medXfer APK for self-sharing over Web Share (#457). */
    fun selfApp(done: (Map<String, Any>?, String?) -> Unit) = later({
        val info = activity.applicationInfo
        val apk = File(info.sourceDir)
        val version = try {
            @Suppress("DEPRECATION")
            activity.packageManager.getPackageInfo(activity.packageName, 0).versionName ?: ""
        } catch (_: Exception) {
            ""
        }
        val abis = apkAbisFromZip(apk).ifEmpty {
            listOfNotNull(abiFromNativeDir(info.nativeLibraryDir) ?: Build.SUPPORTED_ABIS.firstOrNull())
        }
        mapOf(
            "path" to apk.absolutePath,
            "size" to apk.length(),
            "version" to version,
            "abis" to abis,
            "split" to (info.splitSourceDirs?.isNotEmpty() == true),
        )
    }, done)

    private fun updateAppStamps(apps: List<CachedApp>) {
        for (a in apps) appStamps[a.pkg] = a.modifiedMs
    }

    private fun scanAppsFresh(): List<CachedApp> {
        val pm = activity.packageManager
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val seen = mutableSetOf<String>()
        val unique = pm.queryIntentActivities(launcher, 0).filter { ri ->
            val pkg = ri.activityInfo.applicationInfo.packageName
            pkg != activity.packageName && seen.add(pkg)
        }
        // Load labels and APK stats in parallel so even an uncached first launch finishes quickly.
        return unique.parallelStream().map { ri ->
            try {
                val info = ri.activityInfo.applicationInfo
                val apk = File(info.sourceDir)
                CachedApp(
                    pkg = info.packageName,
                    label = ri.loadLabel(pm).toString(),
                    path = apk.absolutePath,
                    size = apk.length(),
                    // Installed in several pieces (Play's splits): the base alone does not install.
                    split = info.splitSourceDirs?.isNotEmpty() == true,
                    modifiedMs = apk.lastModified(),
                )
            } catch (_: Exception) {
                null
            }
        }.collect(java.util.stream.Collectors.toList()).filterNotNull().sortedBy { it.label.lowercase() }
    }

    private fun apkStamp(pkg: String): Long = try {
        val info = activity.packageManager.getApplicationInfo(pkg, 0)
        File(info.sourceDir).lastModified().also { appStamps[pkg] = it }
    } catch (_: Exception) {
        0L
    }

    /** An app's icon cached on disk as lossless/lossy WebP with alpha, decoded on [thumbWorker] (#458). */
    fun appIcon(pkg: String, size: Int, done: (ByteArray?, String?) -> Unit) = laterOn(thumbWorker, {
        val px = size.coerceIn(16, 512)
        val stamp = appStamps[pkg] ?: apkStamp(pkg)
        if (stamp > 0L) {
            readAppIconCache(appIconDir, pkg, stamp, px)?.let { return@laterOn it }
        }
        val drawable = activity.packageManager.getApplicationIcon(pkg)
        val owned = !(drawable is BitmapDrawable && drawable.bitmap.width == px && drawable.bitmap.height == px)
        val bitmap = if (!owned) (drawable as BitmapDrawable).bitmap else
            Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888).also { b ->
                val c = Canvas(b)
                drawable.setBounds(0, 0, px, px)
                drawable.draw(c)
            }
        val bytes = try {
            ByteArrayOutputStream().use { out ->
                bitmap.compress(Bitmap.CompressFormat.WEBP_LOSSY, 90, out)
                out.toByteArray()
            }
        } finally {
            if (owned) bitmap.recycle()
        }
        if (stamp > 0L) {
            writeAppIconCache(appIconDir, pkg, stamp, px, bytes, appIconWrites, APP_ICON_MAX_BYTES)
        }
        bytes
    }, done)

    private fun drawablePng(drawable: android.graphics.drawable.Drawable, size: Int): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(Canvas(bitmap))
        return ByteArrayOutputStream().use { out ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        }
    }

    private fun collection(kind: String): Uri = when (kind) {
        "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        else -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    }

    /**
     * One page of a kind of media (images, video, audio): id, name, path, size, date, album (the
     * folder for images and videos, the album for music), duration. Sorted by [sort] (date, name,
     * size) in the order asked; [search], if any, keeps those whose name or album holds it (plan
     * J8, WP-8.1b: over the whole library, not only the pages already shown); [inAlbum], if any,
     * those of that album only (an album's key, as [albums] gives it).
     */
    fun media(
        kind: String, offset: Int, limit: Int, sort: String, descending: Boolean, search: String, inAlbum: String,
        done: (List<Map<String, Any?>>?, String?) -> Unit,
    ) = later({
        // A folder WhatsApp hides (its key is its path): read from the disk.
        if (inAlbum.startsWith("/")) {
            val dir = hiddenFolders(kind).firstOrNull { it.path == inAlbum } ?: return@later emptyList<Map<String, Any?>>()
            return@later withSizes(pageOf(hiddenRows(kind, dir), offset, limit, sort, descending, search), sizes) { sizeOf(kind, it) }
        }
        val uri = collection(kind)
        val folder = MediaStore.MediaColumns.BUCKET_DISPLAY_NAME
        val album = if (kind == "audio") MediaStore.Audio.Media.ALBUM else folder
        @Suppress("DEPRECATION") // DATA: the path, readable with the access to the media (Android 11+)
        val columns = mutableListOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.DATA,
            MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED, album,
        )
        if (kind != "images") columns.add(MediaStore.MediaColumns.DURATION)
        if (kind == "audio") columns.add(MediaStore.Audio.Media.ARTIST)
        // The proportions, for the mosaic (23 November 2026); turned by the orientation.
        if (kind != "audio") columns.addAll(listOf(MediaStore.MediaColumns.WIDTH, MediaStore.MediaColumns.HEIGHT, MediaStore.MediaColumns.ORIENTATION))
        val by = when (sort) {
            "name" -> MediaStore.MediaColumns.DISPLAY_NAME
            "size" -> MediaStore.MediaColumns.SIZE
            else -> MediaStore.MediaColumns.DATE_MODIFIED
        }
        val args = android.os.Bundle().apply {
            putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(by))
            putInt(
                android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION,
                if (descending) android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING else android.content.ContentResolver.QUERY_SORT_DIRECTION_ASCENDING,
            )
            // Names in the user's order of letters, not by character codes.
            if (sort == "name") putInt(android.content.ContentResolver.QUERY_ARG_SORT_COLLATION, java.text.Collator.SECONDARY)
            val where = mutableListOf<String>()
            val whereArgs = mutableListOf<String>()
            if (search.isNotBlank()) {
                val like = "%" + search.trim().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
                if (kind == "audio") {
                    val artistCol = MediaStore.Audio.Media.ARTIST
                    where.add("(${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ? ESCAPE '\\' OR $album LIKE ? ESCAPE '\\' OR $folder LIKE ? ESCAPE '\\' OR $artistCol LIKE ? ESCAPE '\\')")
                    whereArgs.addAll(listOf(like, like, like, like))
                } else {
                    where.add("(${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ? ESCAPE '\\' OR $folder LIKE ? ESCAPE '\\')")
                    whereArgs.addAll(listOf(like, like))
                }
            }
            if (inAlbum.isNotEmpty()) {
                where.add("$folder = ?")
                whereArgs.add(inAlbum)
            }
            if (where.isNotEmpty()) {
                putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, where.joinToString(" AND "))
                putStringArray(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, whereArgs.toTypedArray())
            }
            putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, limit)
            putInt(android.content.ContentResolver.QUERY_ARG_OFFSET, offset)
        }
        rows(activity.contentResolver.query(uri, columns.toTypedArray(), args, null))
    }, done)

    /**
     * Media folders for [kind] (images, video, audio) grouped by MediaStore BUCKET_DISPLAY_NAME:
     * each folder once, its key for [media], item count, and newest cover id; newest first.
     * Folders hidden by WhatsApp's .nomedia are appended and marked hidden.
     */
    fun albums(kind: String, done: (List<Map<String, Any?>>?, String?) -> Unit) = later({
        val folder = MediaStore.MediaColumns.BUCKET_DISPLAY_NAME
        val found = LinkedHashMap<String, LongArray>() // name -> (count, cover's id, its date)
        activity.contentResolver.query(
            collection(kind), arrayOf(MediaStore.MediaColumns._ID, folder, MediaStore.MediaColumns.DATE_MODIFIED), null, null,
            "${MediaStore.MediaColumns.DATE_MODIFIED} DESC",
        )?.use { c ->
            while (c.moveToNext()) {
                val name = c.getString(1)
                if (name.isNullOrEmpty()) continue
                found.getOrPut(name) { longArrayOf(0, c.getLong(0), c.getLong(2)) }[0]++
            }
        }
        val shown = found.map { (name, v) -> mapOf<String, Any?>("name" to name, "key" to name, "count" to v[0].toInt(), "cover" to v[1], "date" to v[2]) }
        val hidden = hiddenFolders(kind).mapNotNull { dir ->
            val rows = hiddenRows(kind, dir)
            val newest = rows.maxByOrNull { it["modified"] as Long } ?: return@mapNotNull null
            mapOf<String, Any?>("name" to dir.name, "key" to dir.path, "count" to rows.size, "cover" to newest["id"], "date" to newest["modified"], "hidden" to true)
        }
        (shown + hidden).sortedByDescending { it["date"] as Long }
    }, done)

    /**
     * The folders of media received on WhatsApp that a .nomedia keeps out of MediaStore (#448),
     * read with the access to all files; each name once. Never the user's .nomedia changed.
     */
    private fun hiddenFolders(kind: String): List<File> {
        if (kind == "audio" || !android.os.Environment.isExternalStorageManager()) return emptyList()
        val root = android.os.Environment.getExternalStorageDirectory()
        return whatsappFolders(root, kind).filter { it.isDirectory && hiddenFromMediaStore(it, root) }.distinctBy { it.name }
    }

    /** A hidden folder's media as [rows] gives the others, each id kept for its thumbnail. */
    private fun hiddenRows(kind: String, dir: File): List<Map<String, Any?>> = receivedFiles(dir, if (kind == "video") VIDEOS else IMAGES).map { f ->
        val id = outsideId(f.path)
        outside[id] = f.path
        mapOf("id" to id, "name" to f.name, "path" to f.path, "size" to f.length(), "modified" to f.lastModified() / 1000, "album" to dir.name, "duration" to 0L, "width" to 0, "height" to 0)
    }

    /**
     * A file's width and height as shown, and duration in ms, from its header (a photo's EXIF
     * orientation, a video's rotation); null if unreadable.
     */
    private fun sizeOf(kind: String, path: String): LongArray? = try {
        if (kind == "video") {
            MediaMetadataRetriever().use { r ->
                r.setDataSource(path)
                fun read(key: Int) = r.extractMetadata(key)?.toLongOrNull() ?: 0L
                val w = read(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                val h = read(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                val turned = read(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 == 90L
                if (w <= 0 || h <= 0) null else longArrayOf(if (turned) h else w, if (turned) w else h, read(MediaMetadataRetriever.METADATA_KEY_DURATION))
            }
        } else {
            // A JPEG's EXIF reading gives its size too (from its frame header): one read of the
            // file. Another kind's size from its own header, read apart.
            val exif = try {
                ExifInterface(path)
            } catch (e: Exception) {
                null
            }
            var w = exif?.getAttributeInt(ExifInterface.TAG_IMAGE_WIDTH, 0) ?: 0
            var h = exif?.getAttributeInt(ExifInterface.TAG_IMAGE_LENGTH, 0) ?: 0
            if (w <= 0 || h <= 0) {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, bounds)
                w = bounds.outWidth
                h = bounds.outHeight
            }
            if (w <= 0 || h <= 0) {
                null
            } else {
                val turn = exif?.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) ?: ExifInterface.ORIENTATION_NORMAL
                val (sw, sh) = shownSize(w, h, turn)
                longArrayOf(sw.toLong(), sh.toLong(), 0)
            }
        }
    } catch (e: Exception) {
        null
    }

    /**
     * The media of [kind] at these [paths], as [media] gives them: the queue of a folder of the
     * Files tab (24 November 2026). Those MediaStore does not know are left out.
     */
    fun mediaAt(kind: String, paths: List<String>, done: (List<Map<String, Any?>>?, String?) -> Unit) = later({
        val uri = collection(kind)
        val album = if (kind == "audio") MediaStore.Audio.Media.ALBUM else MediaStore.MediaColumns.BUCKET_DISPLAY_NAME
        @Suppress("DEPRECATION")
        val columns = mutableListOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.DATA,
            MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED, album,
        )
        if (kind != "images") columns.add(MediaStore.MediaColumns.DURATION)
        if (kind == "audio") columns.add(MediaStore.Audio.Media.ARTIST)
        if (kind != "audio") columns.addAll(listOf(MediaStore.MediaColumns.WIDTH, MediaStore.MediaColumns.HEIGHT, MediaStore.MediaColumns.ORIENTATION))
        val out = mutableListOf<Map<String, Any?>>()
        // SQLite takes at most 999 arguments: by pieces.
        for (part in paths.chunked(500)) {
            @Suppress("DEPRECATION")
            val where = "${MediaStore.MediaColumns.DATA} IN (${part.joinToString(",") { "?" }})"
            out.addAll(rows(activity.contentResolver.query(uri, columns.toTypedArray(), where, part.toTypedArray(), null)))
        }
        out
    }, done)

    /**
     * A file's content:// address by its path, for another app to read it (« Ouvrir avec »,
     * « Partager »): MediaStore's, which knows the files of the shared storage; null if not.
     */
    fun contentUri(path: String, done: (String?, String?) -> Unit) = later({
        val files = MediaStore.Files.getContentUri("external")
        @Suppress("DEPRECATION")
        activity.contentResolver.query(files, arrayOf(MediaStore.MediaColumns._ID), "${MediaStore.MediaColumns.DATA} = ?", arrayOf(path), null)?.use { c ->
            if (c.moveToFirst()) ContentUris.withAppendedId(files, c.getLong(0)).toString() else null
        }
    }, done)

    private fun rows(cursor: android.database.Cursor?): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        cursor?.use { c ->
            val wi = c.getColumnIndex(MediaStore.MediaColumns.WIDTH)
            val hi = c.getColumnIndex(MediaStore.MediaColumns.HEIGHT)
            val oi = c.getColumnIndex(MediaStore.MediaColumns.ORIENTATION)
            val di = c.getColumnIndex(MediaStore.MediaColumns.DURATION)
            val ari = c.getColumnIndex(MediaStore.Audio.Media.ARTIST)
            while (c.moveToNext()) {
                val w = if (wi >= 0) c.getInt(wi) else 0
                val h = if (hi >= 0) c.getInt(hi) else 0
                val turned = oi >= 0 && (c.getInt(oi) == 90 || c.getInt(oi) == 270)
                val rawArtist = if (ari >= 0) c.getString(ari) ?: "" else ""
                val artist = if (rawArtist == "<unknown>") "" else rawArtist
                out.add(mapOf(
                    "id" to c.getLong(0),
                    "name" to (c.getString(1) ?: ""),
                    "path" to (c.getString(2) ?: ""),
                    "size" to c.getLong(3),
                    "modified" to c.getLong(4),
                    "album" to (c.getString(5) ?: ""),
                    "artist" to artist,
                    "duration" to if (di >= 0) c.getLong(di) else 0L,
                    "width" to if (turned) h else w,
                    "height" to if (turned) w else h,
                ))
            }
        }
        return out
    }

    /** A media's thumbnail as JPEG, decoded at the size shown (UI-1). */
    fun thumbnail(kind: String, id: Long, size: Int, done: (ByteArray?, String?) -> Unit) = laterOn(thumbWorker, {
        withDemand {
            // Outside MediaStore (a folder WhatsApp hides): from the file itself.
            if (id < 0) return@withDemand outside[id]?.let { mediaFileThumb(File(it), size) }
            val uri = ContentUris.withAppendedId(collection(kind), id)
            if (kind == "audio") {
                keptThumbnail(uri, size)
                    ?: runCatching { jpeg(activity.contentResolver.loadThumbnail(uri, Size(size, size), null)) }.getOrNull()
                    ?: embeddedAudioArt(uri, size)
            } else {
                keptThumbnail(uri, size) ?: jpeg(activity.contentResolver.loadThumbnail(uri, Size(size, size), null))
            }
        }
    }, done)

    /** Extracts embedded album cover from an audio track when MediaStore has no cached thumbnail (#461). */
    private fun embeddedAudioArt(uri: Uri, maxSide: Int): ByteArray? = try {
        MediaMetadataRetriever().use { r ->
            r.setDataSource(activity, uri)
            val raw = r.embeddedPicture ?: return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(raw, 0, raw.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
            val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            try {
                jpeg(bmp)
            } finally {
                bmp.recycle()
            }
        }
    } catch (_: Exception) {
        null
    }

    /**
     * Android's own thumbnail as MediaStore keeps it, its bytes read whole: neither decoded nor
     * encoded again here (about 10 ms each, and a long swipe through the photos showed black
     * thumbnails, real test of 23 November 2026). Null when Android gives none that way.
     */
    private fun keptThumbnail(uri: Uri, size: Int): ByteArray? = try {
        val opts = android.os.Bundle().apply { putParcelable(ContentResolver.EXTRA_SIZE, Point(size, size)) }
        activity.contentResolver.openTypedAssetFile(uri, "image/*", opts, null)?.use { afd -> afd.createInputStream().use { it.readBytes() } }
    } catch (e: Exception) {
        null
    }

    // Quality 90: a few tens of kilobytes. Android's thumbnails stop at about 270 px on their
    // short side, whatever is asked (measured on the A57, 23 November 2026): see sharpThumbnail.
    private fun jpeg(bitmap: Bitmap, quality: Int = 90): ByteArray = ByteArrayOutputStream().use { out ->
        bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
        out.toByteArray()
    }

    /**
     * A tile's image, read from the file itself (23 November 2026): Android's thumbnails stop at
     * about 270 px on their short side (236 at the least), which a grid of 3 columns or fewer
     * stretched, blurred. In its own proportions (cropped beyond 1:2 and 3:1, as the mosaic shows
     * it), [height] px tall, less for a wide one that [width] limits: what a mosaic row shows; 3
     * columns show a square of it. Android's own when it is large enough. Measured on the A57:
     * about 115-130 ms for a camera's photo (the decoding itself; BitmapFactory is no quicker,
     * the EXIF thumbnail is 512x236), 20-25 ms for a screenshot, 20-220 ms for a video's frame.
     * So each is made once: kept in the app's cache folder ([sharpDir], at most
     * [sharpMaxBytes]), read again in a few ms, made anew when the photo changes ([modified] in
     * its name).
     */
    fun sharpThumbnail(kind: String, id: Long, height: Int, width: Int, modified: Long, keptOnly: Boolean, done: (ByteArray?, String?) -> Unit) = laterOn(if (keptOnly) thumbWorker else worker, {
        // Outside MediaStore: none; the tile keeps its thumbnail, decoded from the file at its size.
        if (id < 0) return@laterOn null
        withDemand {
            val file = sharpFile(kind, id, modified, height, width)
            if (file.isFile) {
                file.setLastModified(System.currentTimeMillis()) // the least recently seen go first
                file.readBytes()
            } else if (keptOnly) {
                null // not made yet: the screen asks for it to be made once the tile is still
            } else {
                makeSharp(kind, id, height, width).also { keep(file, it) }
            }
        }
    }, done)

    private fun sharpFile(kind: String, id: Long, modified: Long, height: Int, width: Int) = File(sharpDir, "$kind-$id-$modified-${height}x$width.jpg")

    private fun makeSharp(kind: String, id: Long, height: Int, width: Int): ByteArray {
        val uri = ContentUris.withAppendedId(collection(kind), id)
        // Android's own, while it may be large enough: once seen too small 8 times, not asked.
        val quick = if (systemSeen.get() < 8 || systemSide.get() >= height) {
            activity.contentResolver.loadThumbnail(uri, Size(width, width), null).also {
                systemSeen.incrementAndGet()
                systemSide.accumulateAndGet(minOf(it.width, it.height)) { a, b -> maxOf(a, b) }
            }
        } else {
            null
        }
        val full = if (quick != null && cropHeight(quick.width, quick.height) >= needed(quick.width, quick.height, height, width) * 0.98) {
            quick
        } else {
            try {
                if (kind == "video") videoFrame(uri, width) else decodeFor(uri, height, width)
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            } ?: quick ?: activity.contentResolver.loadThumbnail(uri, Size(width, width), null)
        }
        val fitted = fit(full, height, width)
        return try {
            jpeg(fitted)
        } finally {
            if (fitted !== full && fitted !== quick) fitted.recycle()
            if (full !== quick) full.recycle()
            quick?.recycle()
        }
    }

    /** Width over height, within what the mosaic shows (GridLayout's minAspect, maxAspect). */
    private fun shown(w: Int, h: Int) = shownAspect(w, h)

    /** The height an image of w×h needs: [height], less for a wide one that [width] limits. */
    private fun needed(w: Int, h: Int, height: Int, width: Int) = neededThumbHeight(w, h, height, width)

    /** The height of the part of a w×h image shown, cropped to [shown]. */
    private fun cropHeight(w: Int, h: Int): Double = croppedThumbHeight(w, h)

    /** The image of [uri], decoded at the size [fit] needs (never above its own); EXIF turns. */
    private fun decodeFor(uri: Uri, height: Int, width: Int): Bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(activity.contentResolver, uri)) { decoder, info, _ ->
        val (tw, th) = computeDecodeTargetSize(info.size.width, info.size.height, height, width)
        decoder.setTargetSize(tw, th)
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }

    /** A video's frame, within [width] px each way, as large as the video has it. */
    private fun videoFrame(uri: Uri, width: Int): Bitmap? {
        val path = activity.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        } ?: return null
        return ThumbnailUtils.createVideoThumbnail(File(path), Size(width, width), null)
    }

    /** [b] cropped at its centre to the proportions shown, then to the height needed. */
    private fun fit(b: Bitmap, height: Int, width: Int): Bitmap {
        if (b.width <= 0 || b.height <= 0) return b
        val a = b.width.toDouble() / b.height
        val s = shown(b.width, b.height)
        val cw = (if (a > s) Math.round(b.height * s).toInt() else b.width).coerceIn(1, b.width)
        val ch = (if (a < s) Math.round(b.width / s).toInt() else b.height).coerceIn(1, b.height)
        val out = minOf(needed(b.width, b.height, height, width), ch.toDouble())
        val k = (out / ch).toFloat()
        val m = Matrix().apply { setScale(k, k) }
        return Bitmap.createBitmap(b, (b.width - cw) / 2, (b.height - ch) / 2, cw, ch, m, true)
    }

    private val systemSeen = java.util.concurrent.atomic.AtomicInteger(0)
    private val systemSide = java.util.concurrent.atomic.AtomicInteger(0) // the largest short side seen
    private val sharpDir by lazy { File(activity.cacheDir, "sharp").apply { mkdirs() } }
    private val sharpWrites = java.util.concurrent.atomic.AtomicInteger(0)
    private val demand = java.util.concurrent.atomic.AtomicInteger(0) // interactive image work asked by the screen

    private inline fun <T> withDemand(block: () -> T): T {
        demand.incrementAndGet()
        try {
            return block()
        } finally {
            demand.decrementAndGet()
        }
    }

    // The sharp thumbnails made ahead, as a gallery does (23 November 2026: made when first seen,
    // a camera's photo took 70-130 ms; kept, 1 ms). One thread, in the background, newest first,
    // waiting while the screen asks for its own. Dart stops it during a transfer and while the
    // app is away; a new start or a stop ends the one running.
    private val preparer = Executors.newSingleThreadExecutor { r ->
        Thread({
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND)
            r.run()
        }, "medxfer-sharp")
    }
    private val prepareRun = java.util.concurrent.atomic.AtomicInteger(0)

    fun prepareSharp(height: Int, width: Int, on: Boolean) {
        val run = prepareRun.incrementAndGet()
        if (on && !preparer.isShutdown) {
            try {
                preparer.execute { prepare(height, width, run) }
            } catch (_: RejectedExecutionException) {
            }
        }
    }

    private fun prepare(height: Int, width: Int, run: Int) {
        try {
            prepareScan(height, width, run)
        } catch (_: Exception) {
        } catch (_: OutOfMemoryError) {
        }
    }

    private fun prepareScan(height: Int, width: Int, run: Int) {
        if (run != prepareRun.get()) return
        // Another size: a screen of another width, or an older choice.
        sharpDir.listFiles()?.forEach { if (!it.name.endsWith("-${height}x$width.jpg")) it.delete() }
        var total = sharpDir.listFiles()?.sumOf { it.length() } ?: 0L
        val args = android.os.Bundle().apply {
            putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.MediaColumns.DATE_MODIFIED))
            putInt(android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION, android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
        }
        loop@ for (kind in listOf("images", "video")) {
            activity.contentResolver.query(collection(kind), arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DATE_MODIFIED), args, null)?.use { c ->
                while (c.moveToNext()) {
                    if (run != prepareRun.get()) break@loop
                    // The disk's room: the rest is made when seen, the least seen going.
                    if (total > sharpMaxBytes * 7 / 10) break@loop
                    val id = c.getLong(0)
                    val file = sharpFile(kind, id, c.getLong(1), height, width)
                    if (file.isFile) continue
                    while (demand.get() > 0 && run == prepareRun.get()) Thread.sleep(20)
                    try {
                        val bytes = makeSharp(kind, id, height, width)
                        keep(file, bytes)
                        total += bytes.size
                    } catch (_: Exception) {
                        // Unreadable: made, or not, when seen.
                    } catch (_: OutOfMemoryError) {
                    }
                }
            }
        }
    }

    /** Writes [bytes] whole or not at all; past [sharpMaxBytes], the least recently seen go. */
    private fun keep(file: File, bytes: ByteArray) {
        try {
            val part = File(file.parentFile, file.name + "." + Thread.currentThread().id + ".part")
            part.writeBytes(bytes)
            part.renameTo(file)
        } catch (e: Exception) {
            return // a full disk: the image is shown all the same, made again next time
        }
        if (sharpWrites.incrementAndGet() % 40 != 0) return
        val files = sharpDir.listFiles()?.filter { it.name.endsWith(".jpg") }?.sortedBy { it.lastModified() } ?: return
        var total = files.sumOf { it.length() }
        for (f in files) {
            if (total <= sharpMaxBytes * 3 / 4) break
            total -= f.length()
            f.delete()
        }
    }

    /**
     * A photo Flutter would decode through Android on its own drawing thread (HEIC, HEIF, AVIF):
     * decoded here instead, on a worker, at least [width] x [height] px (halved while that holds),
     * as JPEG. Flutter's own way froze the screen 0.3 s as a HEIC photo flew open (filmed at 120
     * frames a second, 24 November 2026).
     */
    fun decodePhoto(path: String, width: Int, height: Int, done: (ByteArray?, String?) -> Unit) = later({
        withDemand {
            val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                decoder.setTargetSampleSize(computePhotoSampleSize(info.size.width, info.size.height, width, height))
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
            try {
                jpeg(bitmap, 92)
            } finally {
                bitmap.recycle()
            }
        }
    }, done)

    /** A file's thumbnail by its kind: image, video, PDF (first page), APK (its icon); else null. */
    fun fileThumbnail(path: String, size: Int, done: (ByteArray?, String?) -> Unit) = later({
        withDemand {
            val f = File(path)
            when (f.extension.lowercase()) {
                in IMAGES, in VIDEOS -> mediaFileThumb(f, size)
                "pdf" -> ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                    PdfRenderer(fd).use { pdf ->
                        if (pdf.pageCount <= 0) return@later null
                        pdf.openPage(0).use { page ->
                            if (page.width <= 0 || page.height <= 0) return@later null
                            val maxSide = size.coerceIn(1, MAX_DECODE_SIDE)
                            val scale = maxSide.toFloat() / maxOf(page.width, page.height)
                            val bmp = Bitmap.createBitmap(maxOf(1, (page.width * scale).toInt()), maxOf(1, (page.height * scale).toInt()), Bitmap.Config.ARGB_8888)
                            try {
                                bmp.eraseColor(android.graphics.Color.WHITE)
                                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                jpeg(bmp)
                            } finally {
                                bmp.recycle()
                            }
                        }
                    }
                }
                "apk" -> {
                    val pm = activity.packageManager
                    val info = pm.getPackageArchiveInfo(path, 0)?.applicationInfo ?: return@later null
                    info.sourceDir = path
                    info.publicSourceDir = path
                    drawablePng(info.loadIcon(pm), size)
                }
                else -> null
            }
        }
    }, done)

    /** An image's or a video's thumbnail from its file, [size] px at most each way. */
    private fun mediaFileThumb(f: File, size: Int): ByteArray? = when (f.extension.lowercase()) {
        in IMAGES -> jpeg(ThumbnailUtils.createImageThumbnail(f, Size(size, size), null))
        in VIDEOS -> jpeg(ThumbnailUtils.createVideoThumbnail(f, Size(size, size), null))
        else -> null
    }

    /** A folder's size, all its files (walked on a worker thread). */
    fun dirSize(path: String, done: (Long?, String?) -> Unit) = later({
        File(path).walkTopDown().filter { it.isFile }.sumOf { it.length() }
    }, done)

    /**
     * The files of a category, through MediaStore's index of the whole storage (with the access
     * to all files): documents, ebooks, apps, archives by their extension; large files by size,
     * the largest first.
     */
    fun files(category: String, offset: Int, limit: Int, done: (List<Map<String, Any>>?, String?) -> Unit) = later({
        val uri = MediaStore.Files.getContentUri("external")
        @Suppress("DEPRECATION")
        val columns = arrayOf(MediaStore.Files.FileColumns.DISPLAY_NAME, MediaStore.Files.FileColumns.DATA, MediaStore.Files.FileColumns.SIZE, MediaStore.Files.FileColumns.DATE_MODIFIED)
        val (selection, args, sort) = if (category == "large") {
            Triple("${MediaStore.Files.FileColumns.SIZE} >= ?", arrayOf((LARGE_BYTES).toString()), MediaStore.Files.FileColumns.SIZE)
        } else {
            val exts = CATEGORIES[category] ?: emptyList()
            Triple(exts.joinToString(" OR ") { "${MediaStore.Files.FileColumns.DISPLAY_NAME} LIKE ?" }, exts.map { "%.$it" }.toTypedArray(), MediaStore.Files.FileColumns.DATE_MODIFIED)
        }
        val query = android.os.Bundle().apply {
            putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            putStringArray(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
            putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(sort))
            putInt(android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION, android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
            putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, limit)
            putInt(android.content.ContentResolver.QUERY_ARG_OFFSET, offset)
        }
        val out = mutableListOf<Map<String, Any>>()
        activity.contentResolver.query(uri, columns, query, null)?.use { c ->
            while (c.moveToNext()) {
                val path = c.getString(1) ?: continue
                out.add(mapOf("name" to (c.getString(0) ?: File(path).name), "path" to path, "dir" to false, "size" to c.getLong(2), "modified" to c.getLong(3)))
            }
        }
        out
    }, done)

    /** A folder of the storage: its entries, folders first (needs the access to all files). */
    fun listDir(path: String, done: (List<Map<String, Any>>?, String?) -> Unit) = later({
        val dir = File(path)
        val entries = dir.listFiles() ?: throw IllegalStateException("cannot read $path")
        entries.filter { !it.name.startsWith(".") }
            .sortedWith(compareBy<File>({ !it.isDirectory }, { it.name.lowercase() }))
            .map {
                mapOf(
                    "name" to it.name,
                    "path" to it.absolutePath,
                    "dir" to it.isDirectory,
                    "size" to (if (it.isDirectory) 0L else it.length()),
                    "modified" to it.lastModified() / 1000,
                )
            }
    }, done)

    /**
     * Opens files by path for the core (STO-16): each descriptor leaves Java's hands, the core
     * closes it. A file that cannot be opened is left out. names: what the other device sees.
     */
    fun open(files: List<Map<String, Any?>>, done: (List<Map<String, Any>>?, String?) -> Unit) = later({
        files.mapNotNull { f ->
            val path = f["path"] as? String ?: return@mapNotNull null
            val name = f["name"] as? String ?: File(path).name
            try {
                val pfd = if (path.startsWith("content://")) {
                    activity.contentResolver.openFileDescriptor(Uri.parse(path), "r") ?: return@mapNotNull null
                } else {
                    ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
                }
                mapOf("fd" to pfd.detachFd(), "name" to name)
            } catch (e: Exception) {
                null
            }
        }
    }, done)

    /** Whether the media can be read: the access to all files, or the media permissions. */
    fun mediaAllowed(): Boolean {
        if (android.os.Environment.isExternalStorageManager()) return true
        val perms = if (Build.VERSION.SDK_INT >= 33) MEDIA_PERMISSIONS else arrayOf(android.Manifest.permission.READ_EXTERNAL_STORAGE)
        return perms.all { activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }

    fun close() {
        prepareRun.incrementAndGet()
        unwatch()
        preparer.shutdownNow()
        thumbWorker.shutdown()
        worker.shutdown()
    }

    companion object {
        /** The sharp thumbnails kept on the disk: some 2,000 photos at a mosaic row's height. */
        const val sharpMaxBytes = 300L * 1024 * 1024

        /** Disk cap for cached launcher app icons (#458). */
        private const val APP_ICON_MAX_BYTES = 20L * 1024 * 1024

        /** The paths of the media outside MediaStore given to Dart, by their id ([outsideId]). */
        private val outside = java.util.concurrent.ConcurrentHashMap<Long, String>()

        /** Their sizes and durations as read ([sizeOf]), by path and date ([withSizes]). */
        private val sizes = java.util.concurrent.ConcurrentHashMap<String, LongArray>()

        private val IMAGES = setOf("jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "avif")
        private val VIDEOS = setOf("mp4", "mkv", "mov", "avi", "webm", "3gp", "m4v", "ts", "wmv")
        private const val LARGE_BYTES = 100L * 1024 * 1024
        private val CATEGORIES = mapOf(
            "documents" to listOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "txt", "rtf", "csv", "md"),
            "ebooks" to listOf("epub", "mobi", "azw", "azw3", "fb2", "djvu", "cbz", "cbr"),
            "apks" to listOf("apk", "apks", "xapk", "apkm"),
            "archives" to listOf("zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"),
        )
        val MEDIA_PERMISSIONS = arrayOf(
            android.Manifest.permission.READ_MEDIA_IMAGES,
            android.Manifest.permission.READ_MEDIA_VIDEO,
            android.Manifest.permission.READ_MEDIA_AUDIO,
        )
    }
}
