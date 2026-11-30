package com.charkle.android

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Lightweight translucent redirect receiver (AppAuth-style) for `charkle-android://oauth/...`.
 *
 * Launching `MainActivity` with `FLAG_ACTIVITY_CLEAR_TOP | FLAG_ACTIVITY_SINGLE_TOP` automatically
 * dismisses the Chrome Custom Tab sitting above `MainActivity` on the task stack and delivers the
 * callback URI cleanly via `MainActivity.onNewIntent` without spawning duplicate MainActivity copies.
 */
class OAuthRedirectActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val forward = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = intent?.data
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        startActivity(forward)
        finish()
    }
}
