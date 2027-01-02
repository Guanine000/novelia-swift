//
//  PlatformTypes.swift
//  YueduCoreTextTypography
//
//  One name for each UIKit/AppKit type the package's code and public API use, so the same
//  source builds for iOS and macOS. On iOS every name is the UIKit type itself, so iOS
//  callers keep passing and receiving UIFont, UIColor and UIImage unchanged.
//

#if canImport(UIKit)
import UIKit

public typealias PlatformColor = UIColor
public typealias PlatformFont = UIFont
public typealias PlatformFontDescriptor = UIFontDescriptor
public typealias PlatformImage = UIImage
public typealias PlatformBezierPath = UIBezierPath
public typealias PlatformEdgeInsets = UIEdgeInsets
#elseif canImport(AppKit)
import AppKit

public typealias PlatformColor = NSColor
public typealias PlatformFont = NSFont
public typealias PlatformFontDescriptor = NSFontDescriptor
public typealias PlatformImage = NSImage
public typealias PlatformBezierPath = NSBezierPath
public typealias PlatformEdgeInsets = NSEdgeInsets
#endif
