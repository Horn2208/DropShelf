# AluKit

Gebürstetes Aluminium für SwiftUI auf macOS 14+. Ein Metal-Shader rechnet den Glanz pro Pixel
(anisotropes Ward-BRDF: längs der Rillen glatt, quer rau, dazu eine verwischte Umgebung und eine polierte Fase).
Fehlt der Shader, zeichnet `AluSurface` eine gecachte Schliff-Textur (`BrushedTexture`) mit aufgemaltem Glanzstreifen.

Stammt aus DropShelf (Namenskarte, früheres Alu-Einstellungsfenster) und kennt nichts von der App.

## Bausteine

| API | Zweck |
| --- | --- |
| `AluSurface(shape:shine:tone:gloss:edges:tiled:curvature:brushing:pressed:)` | Alu-Fläche, erhaben oder flach |
| `.aluWindowLight()` | Glanz folgt der Fensterposition (einmal pro Fenster auf die Wurzel-View) |
| `AluChip(shape:tone:accent:shadow:pressed:)` | flache, ruhige Fläche für Pillen, Kästchen, Auswahl |
| `.aluInset(_:fill:)` | ins Metall eingelassene Fläche für Text und Bedienelemente |
| `AluEdges(shape:c:width:pressed:)` | Fase und Außenkante allein |
| `AluPressStyle()` | Knopfstil, gibt „gedrückt“ an `AluChip`/`AluSurface` im Label weiter |
| `AluPillToggleStyle(accent:trailing:forcePressed:)` | Pille als echter Schalter (Tab, Leertaste, VoiceOver „an/aus“) |
| `AluPillPicker(options:selection:accent:)` | Pillen-Auswahl, gewählte Pille gleitet als Glas-Linse hinüber |
| `Color.aluWindow`, `.aluRaised`, `.aluPolished`, `.aluText`, `.aluTextSecondary`, `.aluInsetFill`, `.aluAccent` | Töne für Hell/Dunkel, Text ≥ 4,5:1 |
| `BrushedTexture`, `AluShader.available` | Ersatz-Textur, Prüfung ob der Shader geladen ist |
| `EnvironmentValues.aluLight`, `.aluPressed` | Lichtlage bzw. Druckzustand von außen setzen |

Akzentfarben sind Parameter; Standard ist `.aluAccent` (tiefes Blau, weiße Schrift ≥ 4,5:1).
Rundungen immer kontinuierlich übergeben (`Capsule(style: .continuous)`, `RoundedRectangle(…, style: .continuous)`).
Debug-Builds: Startargument `-DebugAluNoShader YES` erzwingt den Ersatz ohne Shader.

## Einbinden (lokaler Pfad)

Swift Package Manager:

```swift
dependencies: [.package(path: "../Packages/AluKit")],
targets: [.target(name: "MeineApp", dependencies: ["AluKit"])]
```

XcodeGen (`project.yml`):

```yaml
packages:
  AluKit:
    path: Packages/AluKit
targets:
  MeineApp:
    dependencies:
      - package: AluKit
        product: AluKit
```

Der Shader landet als `default.metallib` im Ressourcen-Bundle `AluKit_AluKit.bundle` und wird über
`ShaderLibrary.bundle(.module)` geladen; dafür ist nichts weiter einzurichten.

## Beispiele

Fläche (Plakette mit Fase, Glanz über `shine` verschiebbar):

```swift
AluSurface(shape: RoundedRectangle(cornerRadius: 12, style: .continuous), shine: 0.3)
    .frame(width: 124, height: 100)
```

Pille als Schalter und Pillen-Auswahl:

```swift
Toggle("PNG", isOn: $png).toggleStyle(AluPillToggleStyle())
AluPillPicker(options: [("system", "System"), ("light", "Hell"), ("dark", "Dunkel")], selection: $mode, accent: .indigo)
```

Fensterlicht (ganzes Fenster in Alu, Glanz wandert mit dem Fenster):

```swift
ContentView()
    .background(AluSurface(shape: Rectangle(), tone: .aluWindow, gloss: 0.7, edges: false, tiled: true, curvature: 0).ignoresSafeArea())
    .aluWindowLight()
```

## Vollständiges Beispiel

`Examples/SettingsView+Alu.swift` ist das komplette Einstellungsfenster von DropShelf in Alu (Stand 3.4.0), unverändert
als Referenz: Fensterfläche, eingelassene Karten, Seitenleiste mit Glas-Linse, Pillen und Namensfeld zeigen, wie die
Bausteine zusammenspielen. Die Datei liegt außerhalb jedes Targets und wird nicht kompiliert; sie nutzt noch die alten
DropShelf-Namen (`NordicCobalt.aluText` → `Color.aluText`, `aluInset` → `aluInsetFill`, `AluChip(cobalt: true)` →
`AluChip(accent:)`) und App-Typen wie `NameBadge` oder `GlassKit`.

## Tests

```sh
swift build && swift test
```
