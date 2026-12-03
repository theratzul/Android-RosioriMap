package ro.rosiorimap.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.CalendarContract
import android.view.HapticFeedbackConstants
import android.webkit.JavascriptInterface
import android.widget.Toast
import androidx.webkit.WebViewCompat
import org.json.JSONObject

class WebAppInterface(private val activity: Activity) {

    @JavascriptInterface
    fun toast(message: String) {
        activity.runOnUiThread {
            Toast.makeText(activity, message, Toast.LENGTH_SHORT).show()
        }
    }

    @JavascriptInterface
    fun share(title: String, text: String, url: String) {
        activity.runOnUiThread {
            try {
                val sendIntent = Intent().apply {
                    action = Intent.ACTION_SEND
                    putExtra(Intent.EXTRA_TITLE, title)
                    putExtra(Intent.EXTRA_TEXT, "$text\n$url")
                    type = "text/plain"
                }
                val shareIntent = Intent.createChooser(sendIntent, title)
                activity.startActivity(shareIntent)
            } catch (e: Exception) {
                Toast.makeText(activity, "Nu s-a putut partaja linkul", Toast.LENGTH_SHORT).show()
            }
        }
    }

    @JavascriptInterface
    fun dial(phoneNumber: String) {
        activity.runOnUiThread {
            try {
                val clean = phoneNumber.replace(Regex("[^0-9+]"), "")
                val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:$clean"))
                activity.startActivity(intent)
            } catch (e: Exception) {
                Toast.makeText(activity, "Nu s-a putut iniția apelul", Toast.LENGTH_SHORT).show()
            }
        }
    }

    @JavascriptInterface
    fun openMapNavigation(lat: Double, lng: Double, label: String) {
        activity.runOnUiThread {
            try {
                // Try opening geo intent (Google Maps / Waze)
                val uri = Uri.parse("geo:$lat,$lng?q=$lat,$lng(${Uri.encode(label)})")
                val intent = Intent(Intent.ACTION_VIEW, uri)
                activity.startActivity(intent)
            } catch (e: Exception) {
                // Fallback to web browser Google Maps
                try {
                    val webUri = Uri.parse("https://www.google.com/maps/dir/?api=1&destination=$lat,$lng")
                    activity.startActivity(Intent(Intent.ACTION_VIEW, webUri))
                } catch (_: Exception) {}
            }
        }
    }

    @JavascriptInterface
    fun openPilgrimageRoute(
        originLat: Double,
        originLng: Double,
        waypointsPipeSeparated: String,
        destLat: Double,
        destLng: Double,
        destLabel: String
    ) {
        activity.runOnUiThread {
            try {
                val builder = Uri.parse("https://www.google.com/maps/dir/").buildUpon()
                    .appendQueryParameter("api", "1")
                    .appendQueryParameter("origin", "$originLat,$originLng")
                    .appendQueryParameter("destination", "$destLat,$destLng")
                    .appendQueryParameter("travelmode", "walking")
                if (waypointsPipeSeparated.isNotBlank()) {
                    builder.appendQueryParameter("waypoints", waypointsPipeSeparated)
                }
                activity.startActivity(Intent(Intent.ACTION_VIEW, builder.build()))
            } catch (e: Exception) {
                openMapNavigation(destLat, destLng, destLabel)
            }
        }
    }

    @JavascriptInterface
    fun addChurchEventToCalendar(
        title: String,
        description: String,
        location: String,
        startMillis: Long,
        endMillis: Long
    ) {
        activity.runOnUiThread {
            try {
                val intent = Intent(Intent.ACTION_INSERT).apply {
                    data = CalendarContract.Events.CONTENT_URI
                    putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, startMillis)
                    putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endMillis)
                    putExtra(CalendarContract.Events.TITLE, title)
                    putExtra(CalendarContract.Events.DESCRIPTION, description)
                    putExtra(CalendarContract.Events.EVENT_LOCATION, location)
                }
                activity.startActivity(intent)
            } catch (e: Exception) {
                Toast.makeText(activity, "Nu s-a găsit o aplicație de Calendar instalată", Toast.LENGTH_SHORT).show()
            }
        }
    }

    @JavascriptInterface
    fun setSwipeRefreshEnabled(enabled: Boolean) {
        (activity as? MainActivity)?.setSwipeRefreshEnabled(enabled)
    }

    @JavascriptInterface
    fun hapticTick() {
        activity.runOnUiThread {
            try {
                val flag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                    HapticFeedbackConstants.CLOCK_TICK
                } else {
                    HapticFeedbackConstants.KEYBOARD_TAP
                }
                activity.window.decorView.performHapticFeedback(flag)
            } catch (_: Exception) {}
        }
    }

    @JavascriptInterface
    fun getPlatformInfo(): String {
        return try {
            val webViewPkg = WebViewCompat.getCurrentWebViewPackage(activity)
            JSONObject().apply {
                put("platform", "android")
                put("sdkInt", Build.VERSION.SDK_INT)
                put("model", Build.MODEL ?: "Android")
                put("appVersion", getAppVersion())
                put("webViewVersion", webViewPkg?.versionName ?: "unknown")
            }.toString()
        } catch (_: Exception) {
            "{\"platform\":\"android\",\"sdkInt\":${Build.VERSION.SDK_INT}}"
        }
    }

    @JavascriptInterface
    fun isAndroidApp(): Boolean = true

    @JavascriptInterface
    fun getAppVersion(): String = "1.0.0"

    @JavascriptInterface
    fun getAuthor(): String = "Popa Bogdan (theratzul) - devops/linux admin/christian"

    @JavascriptInterface
    fun showAbout() {
        activity.runOnUiThread {
            com.google.android.material.dialog.MaterialAlertDialogBuilder(activity)
                .setTitle(R.string.about_title)
                .setMessage(activity.getString(R.string.about_description))
                .setPositiveButton(android.R.string.ok, null)
                .show()
        }
    }
}
