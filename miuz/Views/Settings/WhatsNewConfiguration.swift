//
//  WhatsNewConfiguration.swift
//  myPlayer2
//
//  miuz - WhatsNewKit configuration for feature announcements
//

import SwiftUI
import WhatsNewKit

// MARK: - WhatsNew Configuration

enum WhatsNewConfiguration {

    /// First-install onboarding overview for new users.
    static let welcome = WhatsNew(
        title: "欢迎使用 miuz",
        features: [
            WhatsNew.Feature(
                image: .init(systemName: "square.stack.3d.up.fill", foregroundColor: .indigo),
                title: "本地曲库管理",
                subtitle: "自动联网搜索封面、歌词与元数据，省心且稳定。更有关键词搜歌、卡片展示等趣味功能。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "sparkles.rectangle.stack.fill", foregroundColor: .pink),
                title: "别出心裁的播放界面",
                subtitle: SkinRegistry.customizationEnabled
                    ? "动态取色，艺术背景，自定义皮肤，旨在提供不一样的聆听体验。"
                    : "动态取色与艺术背景，提供不一样的聆听体验。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "slider.vertical.3", foregroundColor: .orange),
                title: "专业音频处理",
                subtitle: "内置 DSP 音效处理链，支持参数均衡、等响度补偿和自定义效果等，听到你想要的声音。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "waveform.path.ecg.rectangle.fill", foregroundColor: .green),
                title: "实时音频可视化",
                subtitle: "从 LED 到 Apple 风格频谱，在简约几何中感受音乐律动。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "point.3.connected.trianglepath.dotted", foregroundColor: .purple),
                title: "MCP 与自动化协议支持",
                subtitle: "内置 MCP 协议，可连接 AI Agent，自动完成复杂曲库整理、元数据修改与播放管理。"
            )
        ],
        primaryAction: .init(
            title: "继续",
            backgroundColor: .accentColor
        )
    )

    /// The current What's New content. Display version is separate from the build gate.
    static let current = WhatsNew(
        version: WhatsNewConfig.whatsNewVersion,
        title: "miuz 新特性",
        features: [
            WhatsNew.Feature(
                image: .init(systemName: "sparkles", foregroundColor: .blue),
                title: "全新独立品牌 miuz",
                subtitle: "轻量化应用体积与全新图标，支持独立资料库与一键补全曲目元数据。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "person.2.fill", foregroundColor: .pink),
                title: "统一元数据与多艺人整理",
                subtitle: "整合 QQ 音乐、网易云、MusicBrainz、Cover Art Archive 与 LRCLIB，自动识别合作艺人并提示合并别名。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "waveform", foregroundColor: .green),
                title: "重新调校的频谱",
                subtitle: "频段响应和起伏更接近 Apple 的频谱效果，更加还原音乐跳动。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "magnifyingglass", foregroundColor: .orange),
                title: "设置项可以搜索了",
                subtitle: "输入关键词或拼音首字母，就能跳到对应设置。也可以在外观设置里换上自己的主页座右铭。"
            ),
            WhatsNew.Feature(
                image: .init(systemName: "music.note.list", foregroundColor: .purple),
                title: "更多音乐格式",
                subtitle: "新增 APE、WavPack 和 DSD 等格式支持，CUE 整轨与 SACD ISO 可按曲目导入。也可以把视频导入为歌曲，用视频画面作动态封面。"
            )
        ],
        primaryAction: .init(
            title: "继续",
            backgroundColor: .accentColor
        )
    )
}
