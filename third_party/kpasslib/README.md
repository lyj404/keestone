# kpasslib 1.1.3

The Dart runtime sources are from [kpasslib 1.1.3](https://pub.dev/packages/kpasslib/versions/1.1.3), distributed under the included MIT license.

Keestone copies unprotected KDBX 4 attachments in `KdbxHeader._readBinary` so an open attachment cannot retain the entire decoded vault payload. Attachment IDs still come from the original inner-header parsing path.
