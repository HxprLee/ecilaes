package org.hxprlee.ecilaes

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.os.Build
import android.provider.MediaStore
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Publishes a finished download into the shared Music library.
 *
 * On targetSdk 34 the app cannot write into the public Music folder directly.
 * MediaStore is the sanctioned door: a row is inserted, the bytes are streamed
 * into it, and only then is it made visible. The [IS_PENDING] flag is what keeps
 * a half-written file from being scanned (and played) while it is copied.
 */
class MediaStorePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
  private lateinit var channel: MethodChannel
  private var context: Context? = null

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel = MethodChannel(binding.binaryMessenger, "org.hxprlee.ecilaes/mediastore")
    channel.setMethodCallHandler(this)
    context = binding.applicationContext
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel.setMethodCallHandler(null)
    context = null
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "insertAudio" -> {
        val displayName = call.argument<String>("displayName")
        val mimeType = call.argument<String>("mimeType")
        val relativePath = call.argument<String>("relativePath")
        val sourcePath = call.argument<String>("sourcePath")
        if (displayName.isNullOrEmpty() || mimeType.isNullOrEmpty() ||
            relativePath.isNullOrEmpty() || sourcePath.isNullOrEmpty()
        ) {
          result.error("CODE_INSERT_FAILED", "displayName, mimeType, relativePath and sourcePath are required", null)
          return
        }
        val ctx = context
        if (ctx == null) {
          result.error("CODE_INSERT_FAILED", "Context not attached", null)
          return
        }
        try {
          result.success(insertAudio(ctx, displayName, mimeType, relativePath, sourcePath))
        } catch (e: Exception) {
          result.error("CODE_INSERT_FAILED", e.message ?: "insertAudio failed", null)
        }
      }
      else -> result.notImplemented()
    }
  }

  /**
   * Copies [sourcePath] into MediaStore and returns the row's content URI.
   *
   * The row is inserted pending, the bytes are streamed into it, and the flag is
   * cleared last. A failure in between deletes the row, so a broken copy never
   * shows up in the library.
   */
  private fun insertAudio(
      ctx: Context,
      displayName: String,
      mimeType: String,
      relativePath: String,
      sourcePath: String,
  ): String {
    val source = File(sourcePath)
    if (!source.exists()) throw IllegalArgumentException("File does not exist: $sourcePath")

    val collection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    } else {
      MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
    }

    // One row per (relative path, display name): a second insert of the same
    // track updates the existing row instead of duplicating it.
    val existing = ctx.contentResolver.query(
        collection,
        arrayOf(MediaStore.Audio.Media._ID),
        "${MediaStore.Audio.Media.RELATIVE_PATH} = ? AND ${MediaStore.Audio.Media.DISPLAY_NAME} = ?",
        arrayOf(relativePath, displayName),
        null,
    )?.use { cursor ->
      if (cursor.moveToFirst()) cursor.getLong(0) else null
    }
    if (existing != null) {
      return android.content.ContentUris.withAppendedId(collection, existing).toString()
    }

    val values = ContentValues().apply {
      put(MediaStore.Audio.Media.DISPLAY_NAME, displayName)
      put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
      put(MediaStore.Audio.Media.RELATIVE_PATH, relativePath)
      put(MediaStore.Audio.Media.IS_MUSIC, 1)
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        put(MediaStore.Audio.Media.IS_PENDING, 1)
      }
    }

    val uri = ctx.contentResolver.insert(collection, values)
        ?: throw IllegalStateException("MediaStore refused the insert")

    try {
      ctx.contentResolver.openOutputStream(uri).use { out ->
        if (out == null) throw IllegalStateException("MediaStore returned no output stream")
        source.inputStream().use { it.copyTo(out) }
      }
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        val done = ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) }
        ctx.contentResolver.update(uri, done, null, null)
      }
    } catch (e: Exception) {
      ctx.contentResolver.delete(uri, null, null)
      throw e
    }

    // The row is visible now, but players read the library index. Ask for a
    // targeted scan of the row's own file (the MediaStore copy), which is what
    // registers it with the rest of the system.
    val scanPath = ctx.contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
      // /proc/self/fd resolves to the real path behind the content URI.
      File("/proc/self/fd/${pfd.fd}").canonicalPath
    }
    if (scanPath != null) {
      MediaScannerConnection.scanFile(ctx, arrayOf(scanPath), arrayOf(mimeType), null)
    }
    return uri.toString()
  }
}
