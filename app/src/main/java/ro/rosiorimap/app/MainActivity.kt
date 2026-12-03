package ro.rosiorimap.app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.webkit.GeolocationPermissions
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.webkit.WebViewAssetLoader
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import ro.rosiorimap.app.databinding.ActivityMainBinding

class MainActivity : AppCompatActivity() {

    private lateinit var binding: ActivityMainBinding
    private var pendingGeoCallback: GeolocationPermissions.Callback? = null
    private var pendingGeoOrigin: String? = null

    private val locationPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { permissions ->
        val granted = permissions[Manifest.permission.ACCESS_FINE_LOCATION] == true ||
                      permissions[Manifest.permission.ACCESS_COARSE_LOCATION] == true
        pendingGeoCallback?.invoke(pendingGeoOrigin, granted, false)
        pendingGeoCallback = null
        pendingGeoOrigin = null
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Status bar & edge-to-edge
        WindowCompat.setDecorFitsSystemWindows(window, true)
        window.statusBarColor = ContextCompat.getColor(this, R.color.background_dark)
        window.navigationBarColor = ContextCompat.getColor(this, R.color.background_dark)

        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)

        setupSwipeRefresh()
        setupWebView()
        setupBackNavigation()

        // Load local bundled web application (preserving shortcut/deep-link hash if present)
        val initialHash = extractTargetHash(intent)
        val startUrl = if (initialHash != null) {
            "https://appassets.androidplatform.net/assets/index.html#$initialHash"
        } else {
            "https://appassets.androidplatform.net/assets/index.html"
        }
        binding.webView.loadUrl(startUrl)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val targetHash = extractTargetHash(intent) ?: return
        navigateWebViewToHash(targetHash)
    }

    private fun extractTargetHash(intent: Intent?): String? {
        if (intent == null) return null
        val extraView = intent.getStringExtra("initial_view")?.trim()
        if (!extraView.isNullOrEmpty()) {
            return when (extraView) {
                "restaurants" -> "map"
                else -> extraView
            }
        }
        val data = intent.data ?: return null
        if (data.scheme == "rosiorimap") {
            val host = data.host.orEmpty()
            val seg = data.pathSegments.firstOrNull().orEmpty()
            return when {
                host == "view" && seg.isNotEmpty() -> seg
                host == "churches" -> "churches"
                host == "parks" -> "parks"
                host == "church" && seg.isNotEmpty() -> "church-$seg"
                host == "park" && seg.isNotEmpty() -> "park-$seg"
                host == "map" -> "map"
                else -> null
            }
        }
        return null
    }

    private fun navigateWebViewToHash(targetHash: String) {
        val escaped = targetHash.replace("'", "")
        val script = when {
            escaped == "churches" || escaped == "parks" ->
                "window.showView && window.showView('$escaped');"
            escaped == "map" ->
                "window.showView && window.showView('map', null, 'restaurants');"
            escaped.startsWith("church-") ->
                "window.showView && window.showView('map', '$escaped', 'churches');"
            escaped.startsWith("park-") ->
                "window.showView && window.showView('map', '${escaped.removePrefix("park-")}', 'parks');"
            else ->
                "window.showView && window.showView('menu');"
        }
        binding.webView.evaluateJavascript(script, null)
    }

    fun setSwipeRefreshEnabled(enabled: Boolean) {
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                binding.swipeRefreshLayout.isEnabled = enabled
                if (!enabled) {
                    binding.swipeRefreshLayout.isRefreshing = false
                }
            }
        }
    }

    private fun setupSwipeRefresh() {
        binding.swipeRefreshLayout.setColorSchemeColors(
            ContextCompat.getColor(this, R.color.primary),
            ContextCompat.getColor(this, R.color.secondary)
        )
        binding.swipeRefreshLayout.setProgressBackgroundColorSchemeColor(
            ContextCompat.getColor(this, R.color.surface_dark)
        )
        binding.swipeRefreshLayout.setOnChildScrollUpCallback { _, _ ->
            binding.webView.scrollY > 0
        }
        binding.swipeRefreshLayout.setOnRefreshListener {
            binding.webView.reload()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun setupWebView() {
        val webView = binding.webView

        val assetLoader = WebViewAssetLoader.Builder()
            .setDomain("appassets.androidplatform.net")
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(this))
            .build()

        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            setGeolocationEnabled(true)
            cacheMode = WebSettings.LOAD_DEFAULT
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            userAgentString = "${userAgentString} RosioriMapApp/1.0"
        }

        webView.addJavascriptInterface(WebAppInterface(this), "Android")

        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest
            ): WebResourceResponse? {
                val response = assetLoader.shouldInterceptRequest(request.url) ?: return null
                val path = request.url.path.orEmpty().lowercase()
                if (path.endsWith(".wasm")) {
                    // Android WebViewAssetLoader often falls back to application/octet-stream on .wasm;
                    // WebAssembly.instantiateStreaming strictly requires application/wasm.
                    response.mimeType = "application/wasm"
                    response.encoding = null
                    val headers = response.responseHeaders?.toMutableMap() ?: mutableMapOf()
                    headers["Cross-Origin-Resource-Policy"] = "same-origin"
                    headers["Cache-Control"] = "no-cache"
                    response.responseHeaders = headers
                } else if (path.endsWith(".json") && response.mimeType.isNullOrBlank()) {
                    response.mimeType = "application/json"
                } else if (path.endsWith(".svg") && response.mimeType.isNullOrBlank()) {
                    response.mimeType = "image/svg+xml"
                }
                return response
            }

            override fun shouldOverrideUrlLoading(
                view: WebView,
                request: WebResourceRequest
            ): Boolean {
                val url = request.url.toString()

                // Dial phone number
                if (url.startsWith("tel:")) {
                    try {
                        startActivity(Intent(Intent.ACTION_DIAL, Uri.parse(url)))
                    } catch (_: Exception) {}
                    return true
                }

                // Email
                if (url.startsWith("mailto:")) {
                    try {
                        startActivity(Intent(Intent.ACTION_SENDTO, Uri.parse(url)))
                    } catch (_: Exception) {}
                    return true
                }

                // External map/navigation
                if (url.contains("maps.google.com") || url.startsWith("geo:")) {
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                    } catch (_: Exception) {}
                    return true
                }

                // Local assets remain inside the WebView
                if (url.startsWith("https://appassets.androidplatform.net/")) {
                    return false
                }

                // External websites open in external browser
                return try {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                    true
                } catch (e: Exception) {
                    false
                }
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                super.onPageStarted(view, url, favicon)
                binding.progressBar.visibility = View.VISIBLE
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                binding.progressBar.visibility = View.GONE
                binding.swipeRefreshLayout.isRefreshing = false
            }
        }

        webView.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                binding.progressBar.progress = newProgress
                if (newProgress >= 100) {
                    binding.progressBar.visibility = View.GONE
                }
            }

            override fun onGeolocationPermissionsShowPrompt(
                origin: String,
                callback: GeolocationPermissions.Callback
            ) {
                val hasFineLocation = ContextCompat.checkSelfPermission(
                    this@MainActivity,
                    Manifest.permission.ACCESS_FINE_LOCATION
                ) == PackageManager.PERMISSION_GRANTED

                val hasCoarseLocation = ContextCompat.checkSelfPermission(
                    this@MainActivity,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ) == PackageManager.PERMISSION_GRANTED

                if (hasFineLocation || hasCoarseLocation) {
                    callback.invoke(origin, true, false)
                } else {
                    pendingGeoCallback = callback
                    pendingGeoOrigin = origin
                    locationPermissionLauncher.launch(
                        arrayOf(
                            Manifest.permission.ACCESS_FINE_LOCATION,
                            Manifest.permission.ACCESS_COARSE_LOCATION
                        )
                    )
                }
            }
        }
    }

    private fun setupBackNavigation() {
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                // Check if web application can handle back (e.g. close drawer or modal)
                binding.webView.evaluateJavascript(
                    "(function() { return !!(window.handleBackPressed && window.handleBackPressed()); })();"
                ) { result ->
                    val handled = result?.trim() == "true"
                    if (!handled) {
                        if (binding.webView.canGoBack()) {
                            binding.webView.goBack()
                        } else {
                            isEnabled = false
                            onBackPressedDispatcher.onBackPressed()
                            isEnabled = true
                        }
                    }
                }
            }
        })
    }

    override fun onCreateOptionsMenu(menu: Menu): Boolean {
        menuInflater.inflate(R.menu.main_menu, menu)
        return true
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        return when (item.itemId) {
            R.id.menu_churches -> {
                binding.webView.evaluateJavascript(
                    "window.showView && window.showView('churches');",
                    null
                )
                true
            }
            R.id.menu_parks -> {
                binding.webView.evaluateJavascript(
                    "window.showView && window.showView('parks');",
                    null
                )
                true
            }
            R.id.menu_about -> {
                showAboutDialog()
                true
            }
            else -> super.onOptionsItemSelected(item)
        }
    }

    private fun showAboutDialog() {
        MaterialAlertDialogBuilder(this)
            .setTitle(R.string.about_title)
            .setMessage(getString(R.string.about_description))
            .setPositiveButton(android.R.string.ok, null)
            .show()
    }

    override fun onDestroy() {
        binding.webView.destroy()
        super.onDestroy()
    }
}
