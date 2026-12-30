// SPDX-License-Identifier: Apache-2.0
package test.moondng.phone;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.provider.MediaStore;
import android.util.Log;
import android.webkit.*;
import java.util.Arrays;

// Disposable emulator only. The host supplies two ordinary picker intents.
// Leave download, share, storage permissions and service workers at their defaults.
public final class MainActivity extends Activity {
    private ValueCallback<Uri[]> pending;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        WebView.setWebContentsDebuggingEnabled(true);
        WebView page = new WebView(this);
        setContentView(page);
        page.getSettings().setJavaScriptEnabled(true);
        page.getSettings().setDomStorageEnabled(true);
        page.setWebViewClient(new WebViewClient());
        page.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> reply,
                                                        FileChooserParams params) {
                Log.i("PhonePick", Arrays.toString(params.getAcceptTypes()));
                pending = reply;
                new AlertDialog.Builder(MainActivity.this)
                    .setItems(new String[]{"Photos", "Files"}, (d, which) -> {
                        Intent intent = which == 0
                            ? new Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*")
                            : new Intent(Intent.ACTION_OPEN_DOCUMENT)
                                  .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
                        startActivityForResult(intent, 1);
                    })
                    .setOnCancelListener(d -> finishPick(null))
                    .show();
                return true;
            }
        });
        page.loadUrl("http://localhost:8765/");
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        if (request == 1) finishPick(result == RESULT_OK && data != null ? data.getData() : null);
    }

    private void finishPick(Uri uri) {
        Log.i("PhonePick", String.valueOf(uri));
        if (pending != null) pending.onReceiveValue(uri == null ? null : new Uri[]{uri});
        pending = null;
    }
}
