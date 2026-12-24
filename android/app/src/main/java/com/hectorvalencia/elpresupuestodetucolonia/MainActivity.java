package com.hectorvalencia.elpresupuestodetucolonia;

import android.Manifest;
import android.app.Activity;
import android.app.DownloadManager;
import android.content.ContentValues;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.provider.MediaStore;
import android.util.Base64;
import android.webkit.GeolocationPermissions;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.URLUtil;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStream;
import java.util.Locale;

/**
 * El Presupuesto de tu Colonia v1.9 — © 2026 Héctor Valencia.
 * WebView con foto (selector de archivos), micrófono (pregúntale por voz),
 * ubicación opcional, descarga de tarjetas/respaldos y
 * voz de lectura nativa en español (puente AndroidTTS, v1.3.1).
 * Todo el contenido vive en assets (59 pantallas, 7 categorías, sin internet); nada se sube a ningún servidor.
 */
public class MainActivity extends Activity {
    private static final int REQ_FILE = 1001;
    private static final int REQ_AUDIO = 1002;
    private static final int REQ_LOCATION = 1003;

    private WebView web;
    private ValueCallback<Uri[]> fileCallback;
    private PermissionRequest pendingPermission;
    private String pendingGeoOrigin;
    private TextToSpeech tts;
    private volatile boolean ttsReady = false;
    private volatile String ttsStatus = "preparando";
    private volatile String pendingSpeakText = null;
    private GeolocationPermissions.Callback pendingGeoCallback;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        web = new WebView(this);
        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(true);
        settings.setMediaPlaybackRequiresUserGesture(false);
        settings.setLoadWithOverviewMode(true);
        settings.setUseWideViewPort(true);
        settings.setGeolocationEnabled(true);
        web.addJavascriptInterface(new Downloader(), "AndroidDownloader");
        web.addJavascriptInterface(new TtsBridge(), "AndroidTTS");
        initTts();

        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                if (fileCallback != null) fileCallback.onReceiveValue(null);
                fileCallback = callback;
                Intent intent = new Intent(Intent.ACTION_GET_CONTENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType("*/*");
                intent.putExtra(Intent.EXTRA_MIME_TYPES,
                        new String[]{"image/*", "application/json", "text/plain", "text/csv"});
                try {
                    startActivityForResult(
                            Intent.createChooser(intent, "Elige una foto o tu respaldo"), REQ_FILE);
                } catch (Exception e) {
                    fileCallback = null;
                    return false;
                }
                return true;
            }

            @Override
            public void onPermissionRequest(final PermissionRequest request) {
                // Micrófono (voces) y cámara (espejo con cámara) vía getUserMedia.
                runOnUiThread(() -> {
                    boolean wantsCamera = false;
                    for (String r : request.getResources()) {
                        if (PermissionRequest.RESOURCE_VIDEO_CAPTURE.equals(r)) wantsCamera = true;
                    }
                    String needed = wantsCamera
                            ? Manifest.permission.CAMERA
                            : Manifest.permission.RECORD_AUDIO;
                    if (checkSelfPermission(needed) == PackageManager.PERMISSION_GRANTED) {
                        request.grant(request.getResources());
                    } else {
                        pendingPermission = request;
                        requestPermissions(new String[]{needed}, REQ_AUDIO);
                    }
                });
            }

            @Override
            public void onGeolocationPermissionsShowPrompt(
                    String origin, GeolocationPermissions.Callback callback) {
                if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)
                        == PackageManager.PERMISSION_GRANTED
                        || checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
                        == PackageManager.PERMISSION_GRANTED) {
                    callback.invoke(origin, true, false);
                } else {
                    pendingGeoOrigin = origin;
                    pendingGeoCallback = callback;
                    requestPermissions(new String[]{
                            Manifest.permission.ACCESS_FINE_LOCATION,
                            Manifest.permission.ACCESS_COARSE_LOCATION}, REQ_LOCATION);
                }
            }
        });

        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                Uri url = request.getUrl();
                String scheme = url.getScheme();
                if ("file".equals(scheme) || "blob".equals(scheme) || "data".equals(scheme)) {
                    return false;
                }
                // Enlaces externos (WhatsApp, Facebook, Google Maps, descarga) salen a su app/navegador.
                try {
                    startActivity(new Intent(Intent.ACTION_VIEW, url));
                } catch (Exception ignored) {
                    return false;
                }
                return true;
            }
        });

        web.setDownloadListener((url, userAgent, contentDisposition, mimeType, contentLength) -> {
            String name = URLUtil.guessFileName(url, contentDisposition, mimeType);
            if (url.startsWith("blob:") || url.startsWith("data:")) {
                // La imagen Antes/Después nace como blob: se pasa a base64 y se guarda en Descargas.
                String js = "(function(){fetch('" + url + "').then(r=>r.blob()).then(b=>{"
                        + "var fr=new FileReader();fr.onload=function(){"
                        + "AndroidDownloader.saveBase64(fr.result.split(',')[1],'" + name + "','" + mimeType + "')};"
                        + "fr.readAsDataURL(b)}).catch(function(){})})()";
                web.evaluateJavascript(js, null);
            } else {
                try {
                    DownloadManager.Request req = new DownloadManager.Request(Uri.parse(url));
                    req.setNotificationVisibility(
                            DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED);
                    req.setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name);
                    ((DownloadManager) getSystemService(DOWNLOAD_SERVICE)).enqueue(req);
                    Toast.makeText(this, "Descargando " + name, Toast.LENGTH_SHORT).show();
                } catch (Exception e) {
                    try {
                        startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
                    } catch (Exception ignored) {
                    }
                }
            }
        });

        setContentView(web);
        if (savedInstanceState == null) {
            web.loadUrl("file:///android_asset/index.html");
        } else {
            web.restoreState(savedInstanceState);
        }
    }

    /** Voz de lectura nativa v1.3.1: el WebView no garantiza speechSynthesis. */
    private void initTts() {
        try {
            tts = new TextToSpeech(this, status -> {
                if (status != TextToSpeech.SUCCESS || tts == null) {
                    ttsReady = false;
                    ttsStatus = "error:sin-motor";
                    notifyJs("error", "sin motor de voz en el celular");
                    return;
                }
                int r = tts.setLanguage(new Locale("es", "MX"));
                String idioma = "es-MX";
                if (r == TextToSpeech.LANG_MISSING_DATA
                        || r == TextToSpeech.LANG_NOT_SUPPORTED) {
                    r = tts.setLanguage(new Locale("es"));
                    idioma = "es";
                }
                if (r == TextToSpeech.LANG_MISSING_DATA
                        || r == TextToSpeech.LANG_NOT_SUPPORTED) {
                    ttsReady = false;
                    ttsStatus = "error:sin-espanol";
                    notifyJs("error", "el motor de voz no trae español");
                    return;
                }
                tts.setSpeechRate(0.93f);
                tts.setPitch(1.0f);
                tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                    @Override public void onStart(String id) { notifyJs("inicio", ""); }
                    @Override public void onDone(String id) { notifyJs("fin", ""); }
                    @Override public void onError(String id) {
                        notifyJs("error", "la voz se detuvo con error");
                    }
                    @Override public void onError(String id, int code) {
                        notifyJs("error", "la voz se detuvo con error " + code);
                    }
                });
                ttsReady = true;
                ttsStatus = "listo:" + idioma;
                notifyJs("listo", idioma);
                String pending = pendingSpeakText;
                pendingSpeakText = null;
                if (pending != null && !pending.isEmpty()) speakNow(pending);
            });
        } catch (Exception e) {
            ttsReady = false;
            ttsStatus = "error:sin-motor";
        }
    }

    private int speakNow(String text) {
        if (tts == null || !ttsReady) return TextToSpeech.ERROR;
        Bundle params = new Bundle();
        params.putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, "colonia-voz");
        return tts.speak(text, TextToSpeech.QUEUE_FLUSH, params, "colonia-voz");
    }

    private void notifyJs(String tipo, String detalle) {
        runOnUiThread(() -> {
            if (web == null) return;
            String safe = detalle == null ? "" : detalle.replace("\\", "").replace("'", "");
            web.evaluateJavascript(
                    "window.__ttsEvento&&window.__ttsEvento('" + tipo + "','" + safe + "')",
                    null);
        });
    }

    /** Puente JS: AndroidTTS.speak(text) / stop() / isReady() / status(). */
    public class TtsBridge {
        @JavascriptInterface
        public String speak(String text) {
            if (text == null || text.trim().isEmpty()) return "error:texto-vacio";
            if (ttsStatus.startsWith("error")) return ttsStatus;
            if (!ttsReady) {
                pendingSpeakText = text; // se lee sola en cuanto el motor esté listo
                return "preparando";
            }
            return speakNow(text) == TextToSpeech.SUCCESS ? "ok" : "error:no-pudo-leer";
        }

        @JavascriptInterface
        public void stop() {
            pendingSpeakText = null;
            try { if (tts != null) tts.stop(); } catch (Exception ignored) { }
        }

        @JavascriptInterface
        public boolean isReady() { return ttsReady; }

        @JavascriptInterface
        public String status() { return ttsStatus; }
    }

    /** Guarda archivos generados por la app (imagen Antes/Después) en Descargas. */
    public class Downloader {
        @JavascriptInterface
        public void saveBase64(String base64, String name, String mimeType) {
            runOnUiThread(() -> {
                try {
                    byte[] bytes = Base64.decode(base64, Base64.DEFAULT);
                    String safeName = (name == null || name.isEmpty())
                            ? "mi-colonia.png" : name.replaceAll("[^A-Za-z0-9._-]", "_");
                    if (Build.VERSION.SDK_INT >= 29) {
                        ContentValues values = new ContentValues();
                        values.put(MediaStore.Downloads.DISPLAY_NAME, safeName);
                        values.put(MediaStore.Downloads.MIME_TYPE,
                                mimeType == null ? "image/png" : mimeType);
                        Uri uri = getContentResolver().insert(
                                MediaStore.Downloads.EXTERNAL_CONTENT_URI, values);
                        try (OutputStream out = getContentResolver().openOutputStream(uri)) {
                            out.write(bytes);
                        }
                    } else {
                        File dir = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                        try (FileOutputStream out = new FileOutputStream(new File(dir, safeName))) {
                            out.write(bytes);
                        }
                    }
                    Toast.makeText(MainActivity.this,
                            "Archivo guardado en Descargas: " + safeName,
                            Toast.LENGTH_LONG).show();
                } catch (Exception e) {
                    Toast.makeText(MainActivity.this,
                            "No se pudo guardar el archivo. Intenta otra vez.",
                            Toast.LENGTH_LONG).show();
                }
            });
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_FILE && fileCallback != null) {
            Uri[] result = null;
            if (resultCode == RESULT_OK && data != null && data.getData() != null) {
                result = new Uri[]{data.getData()};
            }
            fileCallback.onReceiveValue(result);
            fileCallback = null;
        }
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions,
                                           int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        boolean granted = grantResults.length > 0
                && grantResults[0] == PackageManager.PERMISSION_GRANTED;
        if (requestCode == REQ_AUDIO && pendingPermission != null) {
            if (granted) {
                pendingPermission.grant(pendingPermission.getResources());
            } else {
                pendingPermission.deny();
                Toast.makeText(this,
                        "Sin ese permiso no se puede usar la cámara o el micrófono.",
                        Toast.LENGTH_LONG).show();
            }
            pendingPermission = null;
        } else if (requestCode == REQ_LOCATION && pendingGeoCallback != null) {
            pendingGeoCallback.invoke(pendingGeoOrigin, granted, false);
            pendingGeoCallback = null;
            pendingGeoOrigin = null;
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle outState) {
        super.onSaveInstanceState(outState);
        if (web != null) web.saveState(outState);
    }

    @Override
    protected void onDestroy() {
        try {
            if (tts != null) { tts.stop(); tts.shutdown(); }
        } catch (Exception ignored) { }
        tts = null;
        super.onDestroy();
    }

    @Override
    public void onBackPressed() {
        if (web != null && web.canGoBack()) {
            web.goBack();
        } else {
            super.onBackPressed();
        }
    }
}
