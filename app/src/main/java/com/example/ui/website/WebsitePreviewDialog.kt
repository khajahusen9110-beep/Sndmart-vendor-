package com.example.ui.website

import android.annotation.SuppressLint
import android.content.Intent
import android.net.Uri
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.example.util.WebsiteLinks

/**
 * The website inside the app: the draft (secret preview link) before publishing, or the live website.
 * Only Sndmart website addresses open here; calls, WhatsApp, maps and every other link open in their own app.
 */
@OptIn(ExperimentalMaterial3Api::class)
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun WebsitePreviewDialog(url: String, canPublish: Boolean, onPublish: () -> Unit, onClose: () -> Unit) {
    var loading by remember { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }
    var web by remember { mutableStateOf<WebView?>(null) }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false, dismissOnClickOutside = false)) {
        BackHandler { val w = web; if (w != null && w.canGoBack()) w.goBack() else onClose() }
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().safeDrawingPadding()) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = onClose) { Icon(Icons.Filled.Close, "Band karein") }
                    Text("Preview", fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                    IconButton(onClick = { failed = false; loading = true; web?.reload() }) { Icon(Icons.Filled.Refresh, "Dobara kholein") }
                    if (canPublish) Button(onClick = onPublish, modifier = Modifier.padding(end = 8.dp)) { Text("Publish") }
                }
                if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
                Box(Modifier.fillMaxSize()) {
                    AndroidView(modifier = Modifier.fillMaxSize(), factory = { context ->
                        WebView(context).apply {
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            settings.allowFileAccess = false
                            settings.allowContentAccess = false
                            settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                            settings.setSupportMultipleWindows(false)
                            webViewClient = object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                                    val to = request.url.toString()
                                    if (WebsiteLinks.opensInPreview(to)) return false
                                    if (request.isForMainFrame && WebsiteLinks.opensOutside(to)) {
                                        try { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(to)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } catch (_: Exception) { }
                                    }
                                    return true
                                }
                                override fun onPageFinished(view: WebView, finished: String?) { loading = false }
                                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                                    if (request.isForMainFrame) { loading = false; failed = true }
                                }
                            }
                            if (WebsiteLinks.opensInPreview(url)) loadUrl(url) else { failed = true; loading = false }
                            web = this
                        }
                    }, onRelease = { it.stopLoading(); it.destroy() })
                    if (failed) Surface(Modifier.fillMaxSize()) {
                        Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("Preview nahi khula", fontWeight = FontWeight.Bold, fontSize = 18.sp)
                            Text("Internet check karke dobara koshish karein.", fontSize = 14.sp)
                            Button(onClick = { failed = false; loading = true; web?.loadUrl(url) }, modifier = Modifier.padding(top = 12.dp)) { Text("Dobara koshish karein") }
                        }
                    }
                }
            }
        }
    }
}
