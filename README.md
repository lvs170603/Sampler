# DJ Sampler — Flutter App

A clean, professional DJ pad soundboard app built with Flutter.

---

## Features

- **Grid Layout** — 3-column (default) or 4-column toggle via top-right button
- **Sample Pads** — Each pad plays its assigned audio on tap
- **No Overlap** — Single AudioPlayer instance; previous sound always stopped before new playback
- **No Looping** — `ReleaseMode.stop` enforced explicitly
- **Replay from Start** — Tapping the same pad again restarts the audio
- **Tap Animation** — Scale-down spring effect on every pad press
- **Long Press** — Opens dialog to rename pad or assign/replace audio file
- **Add Sample** — "+" pad opens file picker; new pad appended dynamically
- **Supported formats** — mp3, wav, pcm, cda, ogg, wma, aac, flac, mp4, m4a

---

## Setup

### 1. Dependencies

```yaml
# pubspec.yaml (already included)
audioplayers: ^6.0.0
file_picker: ^8.0.0+1
```

Run:
```bash
flutter pub get
```

---

### 2. Android Permissions

Add to `android/app/src/main/AndroidManifest.xml` (outside `<application>`):

```xml
<uses-permission android:name="android.permission.READ_MEDIA_AUDIO"/>
<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE"
    android:maxSdkVersion="32"/>
```

See `android_manifest_additions.xml` for the full FileProvider snippet.

---

### 3. iOS Permissions

Add to `ios/Runner/Info.plist`:

```xml
<key>NSMicrophoneUsageDescription</key>
<string>Required for audio playback</string>
<key>UISupportsDocumentBrowser</key>
<true/>
<key>LSSupportsOpeningDocumentsInPlace</key>
<true/>
```

---

### 4. Run

```bash
flutter run
```

---

## Audio Logic Summary

```
Tap pad
  └─> audioPlayer.stop()
  └─> audioPlayer.seek(Duration.zero)
  └─> audioPlayer.setReleaseMode(ReleaseMode.stop)   ← no looping
  └─> audioPlayer.play(DeviceFileSource(path))
```

---

## Project Structure

```
lib/
  main.dart          ← entire app (single file, well-commented)
pubspec.yaml
android_manifest_additions.xml
README.md
```
