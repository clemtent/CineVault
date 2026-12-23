# ML Kit text recognition : seul le script latin est embarqué dans l'app.
# Le plugin référence aussi les recognizers chinois/japonais/coréen/devanagari
# (non inclus) → on demande à R8 de ne pas échouer sur ces classes absentes.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text_common.** { *; }
