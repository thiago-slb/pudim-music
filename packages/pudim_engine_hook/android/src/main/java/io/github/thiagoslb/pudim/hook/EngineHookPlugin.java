package io.github.thiagoslb.pudim.hook;

import androidx.annotation.NonNull;
import io.flutter.embedding.engine.plugins.FlutterPlugin;

/**
 * Runs the app's {@link #hook} for every Flutter engine. Channels set up in an Activity's
 * configureFlutterEngine only exist once that Activity opens; when Android Auto (audio_service)
 * starts the app in the background, Dart runs without them. Plugins are attached to every engine
 * before Dart starts, so the app sets this hook in its Application and registers its channels here.
 */
public class EngineHookPlugin implements FlutterPlugin {
    public interface Hook {
        void onAttached(@NonNull FlutterPluginBinding binding);
    }

    public static volatile Hook hook;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        Hook h = hook;
        if (h != null) h.onAttached(binding);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {}
}
