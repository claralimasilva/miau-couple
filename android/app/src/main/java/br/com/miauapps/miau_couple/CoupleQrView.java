package br.com.miauapps.miau_couple;

import android.content.Context;
import android.view.View;
import android.widget.FrameLayout;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.ResultPoint;
import com.journeyapps.barcodescanner.BarcodeCallback;
import com.journeyapps.barcodescanner.BarcodeResult;
import com.journeyapps.barcodescanner.BarcodeView;
import com.journeyapps.barcodescanner.DefaultDecoderFactory;
import io.flutter.plugin.platform.PlatformView;
import java.util.Collections;
import java.util.List;
import java.util.function.Consumer;

/** ZXing local camera preview: no remote decoder, bitmap export or analytics. */
final class CoupleQrView implements PlatformView {
    private final FrameLayout root;
    private BarcodeView barcode;
    private boolean disposed;
    private final Runnable onDispose;

    CoupleQrView(Context context, boolean allowed, Consumer<String> found, Runnable onDispose) {
        root = new FrameLayout(context);
        this.onDispose = onDispose;
        if (!allowed) return;
        barcode = new BarcodeView(context);
        barcode.setUseTextureView(true);
        barcode.setMarginFraction(0.02);
        barcode.getCameraSettings().setContinuousFocusEnabled(true);
        barcode.setDecoderFactory(new DefaultDecoderFactory(Collections.singletonList(BarcodeFormat.QR_CODE)));
        root.addView(barcode, new FrameLayout.LayoutParams(-1, -1));
        barcode.decodeContinuous(new BarcodeCallback() {
            @Override public void barcodeResult(BarcodeResult result) {
                if (disposed || barcode == null) return;
                String value = result.getText();
                if (value == null || value.length() > 200) return;
                String prefix=BuildConfig.MIAU_COUPLE_SHARED_TEST?LanPairing.SHARED_VERSION:LanPairing.VERSION;
                if (!value.startsWith(prefix+":")) {
                    found.accept("");
                    return;
                }
                pause();
                found.accept(value);
            }
            @Override public void possibleResultPoints(List<ResultPoint> points) {}
        });
        root.post(()->{if(!disposed&&barcode!=null)barcode.resume();});
    }

    void pause() {
        if (barcode != null) {
            barcode.pause();
            barcode = null;
            root.removeAllViews();
        }
    }

    @Override public View getView() { return root; }

    @Override public void dispose() {
        if (disposed) return;
        disposed = true;
        pause();
        onDispose.run();
    }
}
