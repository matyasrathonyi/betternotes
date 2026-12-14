# SwiftMath, vendored

- Upstream: https://github.com/mgriebling/SwiftMath
- Version: tag 1.7.3, commit fa8244ed032f4a1ade4cb0571bf87d2f1a9fd2d7 (2025-08-03)
- Licence: MIT (`LICENSE`, Copyright (c) 2023 Computer Inspirations)
- Font kept: Latin Modern Math (`Sources/SwiftMath/mathFonts.bundle/latinmodern-math.otf` and its `.plist` math
  table), under the GUST Font License (`Sources/SwiftMath/mathFonts.bundle/GUST-FONT-LICENSE.txt`).

Changes from upstream, nothing else:
- The eleven other fonts in `mathFonts.bundle` and their licence file (OFL) are removed, about 6.3 MB. SwiftMath loads a
  font only when asked for it by name, and Nib asks only for Latin Modern Math (its default).
- `Package.swift`: the test target is removed (the tests are not copied) and the default localization line dropped.

Nib imports this module in one file only, `App/MarkdownNote/MarkdownMath.swift`, so the typesetter can be swapped or
removed in one commit: delete that file's body, this folder and the two `SwiftMath` lines in `project.yml`.
No network access, no web view.
