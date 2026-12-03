import Foundation
@testable import CloudCodeCore

/// Explicit historical routing fixtures; never shipped in the production catalog.
enum HistoricalProviderCatalogFixture {
    static let tabitokenID = ProviderCatalog.tabitokenID
    static let agentRouterID = ProviderCatalog.agentRouterID
    static let profiles: [ProviderProfile] = {
        let tabitokenModels = [
            "claude-opus-5",
            "claude-opus-5-thinking",
            "claude-opus-4-8",
            "claude-opus-4-8-thinking"
        ]
        let tabitokenFingerprints = [
            "3c792c35105403233657638fa1cbd6f21729180aae1688ef0a33997cac38fc0c",
            "9a8614e9d8d67657747f7d4021165faeaae95233002b58fee4896b375df96a03",
            "143102ddc4e230c63b4cf067cef1eebfbbd30c48a800a1cb23a134b2bcb049a8",
            "9a283d3b577ab04670e8a62553a24d5da3d47bd999b6a0851146cdcd2c0de359",
            "9f5a1119daea8610a0e17ac8a23eb76b4d9ad6ca3292507dd1199eaa7d7ff4b7"
        ]
        let tabitokenSlots = tabitokenFingerprints.enumerated().map { index, fingerprint in
            ProviderKeySlot(
                id: "slot-\(index + 1)",
                label: "Key \(index + 1)",
                fingerprint: fingerprint,
                models: tabitokenModels,
                protocols: [.anthropic]
            )
        }

        let gorouterModels = ["claude-opus-5-thinking", "claude-opus-4-8", "claude-opus-4-8-thinking", "claude-opus-5"]
        let gorouterFingerprints = [
            "f86fb13ce3a8faf2f3818173d6f3b3f9c96ec24ee9b30f799ff79ccc68ba07ff",
            "46767b9792d0cc85290500a9ba5957e88e36071daf4c2a28e55e37a39438a586",
            "de313dfdeee5f931966248c1ceb766f7c84a8f647afe0e5eacad43e2f023dbd5",
            "2cf8e64fbd0111b07706ae8c3ccc77e474ca66bbe155c87e5bef1265d2806ace",
            "bf07bf7dfe7416b22dac7bfd5eecdd92f4f4784973d62ccb801b422088427133"
        ]
        let gorouterSlots = gorouterFingerprints.enumerated().map { index, fingerprint in
            ProviderKeySlot(
                id: "slot-\(index + 1)",
                label: "Key \(index + 1)",
                fingerprint: fingerprint,
                models: gorouterModels,
                protocols: [.anthropic, .openAIChat],
                modelProtocols: index == 0 ? [:] : [
                    "claude-opus-5": [.anthropic, .openAIChat],
                    "claude-opus-4-8": index == 2 ? [.anthropic, .openAIChat] : [.anthropic],
                    "claude-opus-5-thinking": index == 2 ? [.anthropic] : []
                ]
            )
        }

        let shareLLMModels = [
            "kimi-k3", "gpt-5.6-luna", "glm-5.2", "glm-5", "qwen3.8-27b", "agnes-2.5-flash",
            "minimax-m3", "kimi-k2.6", "deepseek-v4-flash-0731", "kimi-k2.5", "grok-4.5",
            "deepseek-v4-pro", "grok-4.6", "Ox Alpha", "deepseek-v4-flash", "deepseek-v4-flash-vision",
            "dots3-note", "gpt-5.6-terra", "hy3", "laguna–s-2.1", "minimax-m2.5", "minimax-m2.7",
            "minimax-m2.7-highspeed", "nemotron-3-ultra", "nemotron-3.5-lightning", "qwen3.7-plus",
            "sensenova-6.8-flash-lite", "sensenova-u1-fast", "step-3.7-flash", "claude-opus-5",
            "qwen3.8-max", "claude-opus-4-8", "LongCat-2.0", "claude-opus-4-6", "gpt-5.6-sol",
            "claude-fable-5", "gemini-3.7-flash", "gpt-5.5", "gemini-3.6-flash", "MiniMax-M3",
            "MiniMax/MiniMax-M3", "Qwen/Qwen3.8-27B", "Tencent-Hunyuan/Hy3", "ZhipuAI/GLM-5.2",
            "claude-opus-5-thinking", "claude-sonnet-4-6", "codex-auto-review", "deepseek-ai/DeepSeek-V4-Pro",
            "deepseek-ai/DeepSeek-V4-Pro-0813", "deepseek-ai/deepseek-v4-flash-0731", "deepseek-v4-flash-free",
            "deepseek-v4-flash-ga-260731", "deepseek-v4-flash-vision-exp", "deepseek/deepseek-v4-flash",
            "deepseek/deepseek-v4-pro", "dots-3-note", "dots-studio/dots-3-note-preview:free", "dots3-note-prev",
            "gemini-3.1-pro-preview", "glm-5.2-free", "glm-5.3", "gpt-5.4-mini", "gpt-image-2", "hy3-free",
            "laguna-s-2.1-free", "mimo-v2.5", "mimo-v2.5-pro", "minimax/minimax-m2.7",
            "minimax/minimax-m2.7-highspeed", "minimaxai/minimax-m3", "moonshotai/kimi-k2.6",
            "moonshotai/kimi-k3", "nemotron-3-ultra-free", "nemotron-3.5-lightning-free",
            "openai/gpt-5.6-luna", "openai/gpt-5.6-terra", "ox-alpha", "qwen/qwen3.7-max",
            "qwen/qwen3.7-plus", "qwen/qwen3.8-max", "qwen3.6-plus", "qwen3.7-max", "stealth/ox-alpha",
            "step-router-v1", "stepfun-ai/step-3.7-flash", "z-ai/glm-5.2"
        ]
        let shareLLMKey1Models = [
            "kimi-k3", "gpt-5.6-luna", "glm-5.2", "glm-5", "qwen3.8-27b", "agnes-2.5-flash",
            "minimax-m3", "kimi-k2.6", "deepseek-v4-flash-0731", "kimi-k2.5", "grok-4.5",
            "deepseek-v4-pro", "grok-4.6", "Ox Alpha", "deepseek-v4-flash", "deepseek-v4-flash-vision",
            "dots3-note", "gpt-5.6-terra", "hy3", "laguna–s-2.1", "minimax-m2.5", "minimax-m2.7",
            "minimax-m2.7-highspeed", "nemotron-3-ultra", "nemotron-3.5-lightning", "qwen3.7-plus",
            "sensenova-6.8-flash-lite", "sensenova-u1-fast", "step-3.7-flash"
        ]

        let sirModels = [
            "claude-fable-5", "claude-opus-4-5-20251101", "claude-opus-4-6", "claude-opus-4-7",
            "claude-opus-4-8", "claude-opus-5", "claude-sonnet-5", "claude-sonnet-4-6",
            "claude-sonnet-4-5-20250929", "claude-haiku-4-5-20251001"
        ]
        let sirFingerprints = [
            "5518d67ffe8f53384a024ed6694276491718bae9e471d007b3196141f09af254",
            "45e186f221e7513eadea431756ea81543f3b54857b8a2aa34508fdc9fd0c4362",
            "5e501665dc1ae5b54751f3d7d23f42b66275fd5dc4068e3fa54b65731267cf92",
            "c7201d5e6e956e2f3520a24e97b296fc31f5111fe80f19595d68c2c75c2219e6",
            "63a730506d6a9418037352bb874c6df7f652159e188e286b6eeadad00afd34a9"
        ]
        let sirSlots = sirFingerprints.enumerated().map { index, fingerprint in
            ProviderKeySlot(
                id: "slot-\(index + 1)",
                label: "Key \(index + 1)",
                fingerprint: fingerprint,
                models: sirModels,
                protocols: [.anthropic, .openAIResponses, .openAIChat]
            )
        }

        return [
            ProviderProfile(
                id: tabitokenID,
                displayName: "Tabitoken",
                baseURL: URL(string: "https://tabitoken.com")!,
                protocols: [.anthropic],
                preferredProtocol: .anthropic,
                authMode: .both,
                models: tabitokenModels,
                keySlots: tabitokenSlots,
                source: .builtIn,
                customModelAllowed: false,
                autoRotateKeys: true
            ),
            ProviderProfile(
                id: "https-ai-fsykk-cn",
                displayName: "ai.fsykk.cn",
                baseURL: URL(string: "https://ai.fsykk.cn")!,
                protocols: [.anthropic],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: ["deepseek-v4-flash", "deepseek-v4-pro", "gemini-3.1-pro", "gemini-3.5-flash", "glm-5", "glm-5.1", "glm-5.2", "kimi-k2.6", "kimi-k3", "step-3.7-flash"],
                keySlots: [ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "9cbadbcbf3a8afdb2ac50501239f8cf47bc9e86b64c127fcc7c1b2f81c8a1975", models: ["deepseek-v4-flash", "deepseek-v4-pro", "gemini-3.1-pro", "gemini-3.5-flash", "glm-5", "glm-5.1", "glm-5.2", "kimi-k2.6", "kimi-k3", "step-3.7-flash"], protocols: [.anthropic])],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
            ProviderProfile(
                id: "ccs-7bdd07431575",
                displayName: "gorouter.app",
                baseURL: URL(string: "https://gorouter.app")!,
                protocols: [.anthropic, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: gorouterModels,
                keySlots: gorouterSlots,
                source: .desktopSnapshot,
                customModelAllowed: true,
                autoRotateKeys: true
            ),
            ProviderProfile(
                id: "https-api-denxio-top",
                displayName: "api.denxio.top",
                baseURL: URL(string: "https://api.denxio.top")!,
                protocols: [.anthropic],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: ["grok-4.5", "grok-imagine-video-1.5", "grok-4.6", "grok-imagine-image-2.0"],
                keySlots: [ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "a913ab95cdfb29203c2725184a9e9db2359b3d5af01d0d0fecebb259a16f30a3", models: ["grok-4.5", "grok-imagine-video-1.5", "grok-4.6", "grok-imagine-image-2.0"], protocols: [.anthropic], modelProtocols: ["grok-4.6": [.anthropic]])],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
            ProviderProfile(
                id: "https-api-justwoker-icu",
                displayName: "api.justwoker.icu",
                baseURL: URL(string: "https://api.justwoker.icu")!,
                protocols: [.anthropic, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: ["claude-opus-5", "claude-opus-5-thinking", "claude-opus-4-8", "claude-opus-4-8-thinking"],
                keySlots: [ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "4b311d96d45555d663e567e0e82b8cddc46d90f02a834ea81a78ed716e690184", models: ["claude-opus-5", "claude-opus-5-thinking", "claude-opus-4-8", "claude-opus-4-8-thinking"], protocols: [.anthropic, .openAIChat], modelProtocols: ["claude-opus-5": [.anthropic], "claude-opus-5-thinking": [.anthropic], "claude-opus-4-8": [.anthropic], "claude-opus-4-8-thinking": [.anthropic]])],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
            ProviderProfile(
                id: "https-sharellm-cn",
                displayName: "sharellm.cn",
                baseURL: URL(string: "https://sharellm.cn")!,
                protocols: [.anthropic, .openAIResponses, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: shareLLMModels,
                keySlots: [
                    ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "f831d2be52423f32eab43109869d0acac38a49814bbb0669cd49b57bfea444eb", models: shareLLMKey1Models, protocols: [.anthropic, .openAIResponses, .openAIChat]),
                    ProviderKeySlot(id: "slot-2", label: "Key 2", fingerprint: "1290d3f87fe1b12bdc3155496d93f6a9ffbc28dd5d622b7c628938e209b0b602", models: shareLLMModels, protocols: [.anthropic, .openAIResponses])
                ],
                source: .desktopSnapshot,
                customModelAllowed: true,
                autoRotateKeys: true
            ),
            ProviderProfile(
                id: "https-agentrouter-org",
                displayName: "agentrouter.org",
                baseURL: URL(string: "https://co.agentrouter.org")!,
                protocols: [.anthropic, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: [
                    "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-5",
                    "gpt-5.5", "gpt-5.6-sol", "kimi-k2.6", "glm-5.1", "glm-5.2", "glm-5.3",
                    "deepseek-v4-flash", "step3p5-code-alpha"
                ],
                keySlots: [ProviderKeySlot(
                    id: "slot-1",
                    label: "Key 1",
                    fingerprint: "105a3fce9a105c41472b926f6448a91be2f9726d5e074adbaaa2206f4d6dbf23",
                    models: [
                        "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-5",
                        "gpt-5.5", "gpt-5.6-sol", "kimi-k2.6", "glm-5.1", "glm-5.2", "glm-5.3",
                        "deepseek-v4-flash", "step3p5-code-alpha"
                    ],
                    protocols: [.anthropic, .openAIChat],
                    modelProtocols: [
                        "claude-opus-4-8": [.anthropic],
                        "claude-opus-4-7": [.anthropic],
                        "claude-opus-4-6": [.anthropic],
                        "claude-opus-5": [.anthropic],
                        "gpt-5.5": [.openAIChat],
                        "gpt-5.6-sol": [.openAIChat, .anthropic],
                        "kimi-k2.6": [.openAIChat],
                        "glm-5.1": [.openAIChat],
                        "glm-5.2": [.openAIChat],
                        "glm-5.3": [.openAIChat, .anthropic],
                        "deepseek-v4-flash": [.openAIChat, .anthropic],
                        "step3p5-code-alpha": [.openAIChat]
                    ]
                )],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
            ProviderProfile(
                id: "https-sirthisway-icu",
                displayName: "sirthisway.icu",
                baseURL: URL(string: "https://sirthisway.icu")!,
                protocols: [.anthropic, .openAIResponses, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: sirModels,
                keySlots: sirSlots,
                source: .desktopSnapshot,
                customModelAllowed: true,
                autoRotateKeys: true
            ),
            ProviderProfile(
                id: "https-vyceai-com",
                displayName: "vyceai.com",
                baseURL: URL(string: "https://vyceai.com")!,
                protocols: [.anthropic, .openAIResponses, .openAIChat],
                preferredProtocol: .openAIResponses,
                authMode: .bearer,
                models: ["claude-sonnet-4-6", "gpt-5.6-luna", "gpt-5.6-new", "gpt-5.6-luna-testing", "deepseek-v4-flash", "deepseek-v4-flash-lr", "nemotron-ultra-550b", "nemotron-vision", "grok-imagine-2", "grok-imagine"],
                keySlots: [ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "f79abeb673144d33c472a21cf54b39cb1bd0c34be0b56a1f645ac84c9a2d2078", models: ["claude-sonnet-4-6", "gpt-5.6-luna", "gpt-5.6-new", "gpt-5.6-luna-testing", "deepseek-v4-flash", "deepseek-v4-flash-lr", "nemotron-ultra-550b", "nemotron-vision", "grok-imagine-2", "grok-imagine"], protocols: [.anthropic, .openAIResponses, .openAIChat], modelProtocols: ["claude-sonnet-4-6": [.openAIResponses], "gpt-5.6-luna": [.openAIChat, .openAIResponses, .anthropic]])],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
            ProviderProfile(
                id: "https-free-supxh-xin",
                displayName: "free.supxh.xin",
                baseURL: URL(string: "https://free.supxh.xin")!,
                protocols: [.anthropic, .openAIResponses, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: ["gemini-3.1-pro", "claude-sonnet-4-5", "claude-opus-4-5", "入梦 Flash", "gemini-3-flash", "gemini-2.5-pro"],
                keySlots: [ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "d02869497356e521250db84b252e7822dff6732cf1672654ddeb8770cfb2c4fd", models: ["gemini-3.1-pro", "claude-sonnet-4-5", "claude-opus-4-5", "入梦 Flash", "gemini-3-flash", "gemini-2.5-pro"], protocols: [.anthropic, .openAIResponses, .openAIChat], modelProtocols: ["入梦 Flash": [.anthropic]])],
                source: .desktopSnapshot,
                customModelAllowed: true
            )
        ]
    }()
}
