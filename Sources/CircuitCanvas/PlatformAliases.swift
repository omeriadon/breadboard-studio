// The renderers are shared with iOS, where UIKit supplies the same font and image API.
#if !os(macOS)
import UIKit

public typealias NSFont = UIFont
public typealias NSFontDescriptor = UIFontDescriptor
public typealias NSImage = UIImage
#endif
