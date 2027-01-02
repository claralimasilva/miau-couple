package br.com.miauapps.miau_couple;

import android.content.Context;
import com.google.firebase.messaging.FirebaseMessaging;
import com.google.firebase.messaging.FirebaseMessagingService;
import com.google.firebase.messaging.RemoteMessage;

/** Content-free wake-up signal: pulls encrypted envelopes via BackgroundService. */
public final class MiauMessagingService extends FirebaseMessagingService {
    private static final String PREFS = "delivery";
    private static final String KEY_TOKEN = "fcm_token";

    static void refreshToken(Context context) {
        try {
            FirebaseMessaging.getInstance().getToken().addOnSuccessListener(token -> {
                if (token == null || token.isEmpty()) return;
                context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                    .edit().putString(KEY_TOKEN, token).apply();
                BackgroundService.syncPushToken(context.getApplicationContext(), token);
            });
        } catch (RuntimeException ignored) {
            // Push registration is best-effort; periodic sync still works.
        }
    }

    @Override
    public void onNewToken(String token) {
        if (token == null || token.isEmpty()) return;
        getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_TOKEN, token).apply();
        BackgroundService.syncPushToken(getApplicationContext(), token);
    }

    @Override
    public void onMessageReceived(RemoteMessage message) {
        if(!"1".equals(message.getData().get("wake")))return;
        BackgroundService.scheduleNow(getApplicationContext(),
            message.getPriority()==RemoteMessage.PRIORITY_HIGH);
    }
}
