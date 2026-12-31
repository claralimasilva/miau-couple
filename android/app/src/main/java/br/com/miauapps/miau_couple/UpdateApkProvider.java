package br.com.miauapps.miau_couple;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import java.io.File;
import java.io.FileNotFoundException;

/** Non-exported read-only provider serving only the single verified update.apk in app cache. */
public final class UpdateApkProvider extends ContentProvider {
    static final String PATH = "/update.apk";
    static final String MIME = "application/vnd.android.package-archive";

    static Uri contentUri(String packageName) {
        return Uri.parse("content://" + packageName + ".updater" + PATH);
    }

    static File updateFile(android.content.Context context) {
        File dir = new File(context.getCacheDir(), "updates");
        return new File(dir, "update.apk");
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode) || uri == null || !PATH.equals(uri.getPath()) || getContext() == null) {
            throw new FileNotFoundException("Invalid update URI");
        }
        File file = updateFile(getContext());
        if (!file.isFile()) {
            throw new FileNotFoundException("Update APK not ready");
        }
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public String getType(Uri uri) {
        return uri != null && PATH.equals(uri.getPath()) ? MIME : null;
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        return null;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        throw new UnsupportedOperationException();
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException();
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException();
    }
}
