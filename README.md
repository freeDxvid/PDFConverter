# DropConvert

A small macOS app to convert files via drag and drop — between PDF,
PowerPoint, JPEG, PNG, TIFF and HEIC. It can also turn Office documents
(Word, PowerPoint) into PDF.

## Features

- Drag a file in, pick an output format (PDF, PPTX, JPEG, PNG, TIFF, HEIC) — done
- PDF → PowerPoint: creates a `.pptx` with one slide per page (each page is
  placed as a high-resolution image, so the layout looks exactly like the PDF)
- PDF → image: exports each page as an image, or as a zip if there are
  multiple pages
- Image → PDF / PowerPoint: wraps the image into a single page / slide
- Image → image: convert between JPEG, PNG, TIFF, HEIC (also reads GIF, BMP, WebP)
- Office documents (`.docx`, `.pptx`, etc.) are converted to PDF first,
  using LibreOffice if installed, otherwise Microsoft Word/PowerPoint or
  Keynote
- Drag the result straight out of the app into Finder, Mail, etc.
- **UPDATE** button: fetches the latest version from GitHub, builds it and
  replaces the installed app

## Tech Stack

- Swift / SwiftUI
- PDFKit, ImageIO, AppKit

## Build

Requires Xcode Command Line Tools on macOS.

```bash
chmod +x build.sh
./build.sh
```

This builds `DropConvert.app` and `DropConvert.dmg` in the project folder
(`NO_DMG=1 ./build.sh` skips the DMG).

## Install & Update

Install or update straight from GitHub (downloads the latest source, builds
it and puts it into `/Applications`):

```bash
curl -fsSL https://raw.githubusercontent.com/freeDxvid/PDFConverter/main/update.sh | bash
```

Easiest: double-click **`Update.command`** in Finder. It pulls the latest
version from GitHub, builds it, installs it to `/Applications` and starts the
app. (If macOS blocks it the first time: right-click → Open.)

Or from a checkout: `./update.sh` (optionally with a target path, e.g.
`./update.sh ~/Applications/DropConvert.app`). Inside the app, just click
**UPDATE**. A log is written to `~/Library/Logs/DropConvert-update.log`.

## Requirements

- macOS 13.0 or later
- Xcode Command Line Tools (`xcode-select --install`) — also needed for updates
- For Office file conversion: LibreOffice, Microsoft Word/PowerPoint, or
  Keynote installed (at least one of them)
