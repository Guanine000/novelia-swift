// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 背景贴着滚动内容顶部，封面只做低对比度衬色，不参与布局和命中测试。
extension View {
    func workBackdrop(url: URL?) -> some View {
        background(alignment: .top) {
            ZStack {
                NoveliaStyle.brandGreen.opacity(0.12)
                if let url {
                    CoverImage(url: url) { Color.clear }.blur(radius: 38).opacity(0.22)
                }
            }
            .frame(height: 260).clipped()
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    func workTitleVisibility(_ compact: Binding<Bool>) -> some View {
        background {
            GeometryReader { geo in
                let collapsed = geo.frame(in: .named("work-scroll")).minY < -65
                Color.clear.onAppear { compact.wrappedValue = collapsed }
                    .onValueChange(of: collapsed) { _, new in compact.wrappedValue = new }
            }
        }
    }
}

struct WorkAction: View {
    let title: String
    let icon: String
    init(_ title: String, _ icon: String) { self.title = title; self.icon = icon }
    var body: some View {
        HStack(spacing: 5) { Image(systemName: icon); Text(title) }
            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
    }
}

struct WorkLinks<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content
    var body: some View {
        Group {
            if typeSize.isAccessibilitySize { VStack(spacing: 0) { content() } }
            else { HStack(spacing: 0) { content() } }
        }
            .buttonStyle(.plain).foregroundStyle(NoveliaStyle.ink)
            .overlay(alignment: .top) { Divider() }.overlay(alignment: .bottom) { Divider() }
    }
}

struct WorkBar<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 14) { content() }
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 9)
            .frame(maxWidth: 760).frame(maxWidth: .infinity).background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
    }
}

struct WorkTool: View {
    let text: String
    let icon: String
    init(_ text: String, _ icon: String) { self.text = text; self.icon = icon }
    var body: some View {
        VStack(spacing: 3) { Image(systemName: icon).font(.title3); Text(text).font(.caption) }
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

struct WorkPrimary: View {
    let text: String
    let subtitle: String
    init(_ text: String, _ subtitle: String) { self.text = text; self.subtitle = subtitle }
    var body: some View {
        VStack(spacing: 2) {
            Text(text).font(.headline)
            if !subtitle.isEmpty { Text(subtitle).font(.caption).lineLimit(1) }
        }.padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(.white).background(NoveliaStyle.brandGreen, in: RoundedRectangle(cornerRadius: 15))
            .accessibilityElement(children: .combine)
    }
}
