# Taste

## Communication
- Communicates in Simplified Chinese; replies in Chinese are expected. Confidence: 0.9

## Workflow
- Expects complete, thorough fixes ("完整修复") for reported issues rather than partial workarounds. Confidence: 0.6
- Values robustness across both dev and packaged builds: when fixing something that only works in one build mode (e.g. app icon shown only in packaged .app), expects a fix that also covers `swift run`/dev mode (e.g. bundling the asset as a SwiftPM resource with fallback logic) and keeps the packaging script consistent. Confidence: 0.8
