# Keep serialization, WebSocket, and Opus codec classes intact if minification is ever enabled.
-keepattributes *Annotation*, Signature
-keep class com.trrn.relay.protocol.** { *; }
-keep class kotlinx.serialization.** { *; }
-keep class org.java_websocket.** { *; }
-keep class io.github.jaredmdobson.concentus.** { *; }
-dontwarn org.slf4j.**
