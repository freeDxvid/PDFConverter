# DropConvert

A small macOS app to convert files via drag and drop — between PDF, JPEG,
and PNG. It can also turn Office documents (Word, PowerPoint) into PDF.

## Features

- Drag a file in, pick an output format (PDF, JPEG, PNG) — done
- PDF → image: exports each page as an image, or as a zip if there are
  multiple pages
- Image → PDF: wraps the image into a single-page PDF
- Office documents (`.docx`, `.pptx`, etc.) are converted to PDF first,
  using LibreOffice if installed, otherwise Microsoft Word/PowerPoint or
  Keynote
- Drag the result straight out of the app into Finder, Mail, etc.

## Tech Stack

- Swift / SwiftUI
- PDFKit, ImageIO, AppKit

## Build

Requires Xcode Command Line Tools on macOS.

```bash
chmod +x build.sh
./build.sh
```

This builds `DropConvert.app` (and a `.dmg` if configured) in the project
folder.

## Requirements

- macOS 13.0 or later
- For Office file conversion: LibreOffice, Microsoft Word/PowerPoint, or
  Keynote installed (at least one of them)
