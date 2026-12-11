package com.falconeye.falcon_eye_mobile

import android.content.ClipData
import android.content.Intent
import android.media.MediaPlayer
import android.print.PrintAttributes
import android.print.PrintManager
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    private var player: MediaPlayer? = null
    private var printView: WebView? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.falconeye/native")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "playSound" -> {
                            player?.release()
                            player = MediaPlayer.create(this, R.raw.falcon_alert)
                                ?: error("Unable to load alert sound")
                            player?.start()
                            result.success(null)
                        }
                        "shareReport" -> {
                            val contents = requireNotNull(call.argument<String>("contents"))
                            val name = requireNotNull(call.argument<String>("name"))
                            shareReport(name, contents)
                            result.success(null)
                        }
                        "printReport" -> printReport(
                            requireNotNull(call.argument<String>("contents")), result
                        )
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("native_operation_failed", error.message, null)
                }
            }
    }

    private fun shareReport(name: String, contents: String) {
        require(Regex("""falcon-eye-\d{4}-\d{2}-\d{2}\.csv""").matches(name))
        val reports = File(cacheDir, "reports")
        val cutoff = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        reports.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.deleteRecursively() }
        val directory = File(reports, UUID.randomUUID().toString())
        check(directory.mkdirs())
        val file = File(directory, name)
        file.writeText(contents)
        val uri = FileProvider.getUriForFile(this, "$packageName.reports", file)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/csv"
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(send, null))
    }

    private fun printReport(contents: String, result: MethodChannel.Result) {
        printView?.destroy()
        val view = WebView(this)
        printView = view
        view.settings.blockNetworkLoads = true
        view.settings.allowFileAccess = false
        view.settings.allowContentAccess = false
        view.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, url: String) {
                view.webViewClient = WebViewClient()
                try {
                    val manager = getSystemService(PrintManager::class.java)
                        ?: error("Print service unavailable")
                    val attributes = PrintAttributes.Builder()
                        .setMediaSize(PrintAttributes.MediaSize.ISO_A4.asLandscape())
                        .build()
                    manager.print("Falcon Eye", view.createPrintDocumentAdapter("Falcon Eye"), attributes)
                    result.success(null)
                } catch (error: Exception) {
                    result.error("print_failed", error.message, null)
                }
            }
        }
        view.loadDataWithBaseURL(null, contents, "text/html", "UTF-8", null)
    }

    override fun onDestroy() {
        player?.release()
        printView?.destroy()
        super.onDestroy()
    }
}
