import Foundation

/// Curated catalog of models the user can run. Built-in Apple engines need no download;
/// speech models are whisper.cpp GGML single files from Hugging Face (ggerganov/whisper.cpp);
/// language models are GGUF single files for the optional cleanup stage.
///
/// NOTE: download sizes are approximate. This list is refreshed against live sources; the
/// framework (download, storage, selection, management) is engine-agnostic, so entries can
/// be added or corrected without touching the rest of the app.
enum ModelCatalog {
    // Fork pin: do not use resolve/main. Each URL uses a fixed commit and each
    // entry sets sha256. The hash is the SHA-256 of the file. Source: Hugging
    // Face LFS metadata of the repo at that commit (api/models/<repo>?blobs=true).
    // To update a model: set the new commit, set the new hash from the same
    // source, and run ModelCatalogTests.
    private static func whisper(_ file: String) -> URL {
        URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/\(file)")!
    }

    static let all: [ModelInfo] = [

        // MARK: Built-in (no download)
        ModelInfo(id: "apple-foundation", displayName: String(localized: "Apple Intelligence"), provider: "Apple",
                  kind: .language, summary: String(localized: "On-device Foundation model. Fallback while a downloaded cleanup model isn\u{2019}t installed."),
                  languages: String(localized: "Multilingual"), sizeMB: 0, quality: 5, speed: 4,
                  downloadURL: nil, fileName: nil, runtime: .apple, license: String(localized: "Apple system")),

        // MARK: Speech - whisper.cpp GGML (Hugging Face ggerganov/whisper.cpp)
        ModelInfo(id: "whisper-tiny-en", displayName: String(localized: "Whisper Tiny (English)"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Fastest, lowest accuracy. Good for quick notes on older Macs."),
                  languages: String(localized: "English"), sizeMB: 75, quality: 2, speed: 5,
                  downloadURL: whisper("ggml-tiny.en.bin"), fileName: "ggml-tiny.en.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f"),
        ModelInfo(id: "whisper-base-en", displayName: String(localized: "Whisper Base (English)"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Fast and light with solid accuracy for everyday dictation."),
                  languages: String(localized: "English"), sizeMB: 142, quality: 3, speed: 5,
                  downloadURL: whisper("ggml-base.en.bin"), fileName: "ggml-base.en.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002"),
        ModelInfo(id: "whisper-small-en", displayName: String(localized: "Whisper Small (English)"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Noticeably more accurate; a good quality/speed balance."),
                  languages: String(localized: "English"), sizeMB: 466, quality: 4, speed: 4,
                  downloadURL: whisper("ggml-small.en.bin"), fileName: "ggml-small.en.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d"),
        ModelInfo(id: "whisper-base", displayName: String(localized: "Whisper Base"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Fast and light, multilingual. Good for quick notes."),
                  languages: String(localized: "Multilingual"), sizeMB: 142, quality: 3, speed: 5,
                  downloadURL: whisper("ggml-base.bin"), fileName: "ggml-base.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"),
        ModelInfo(id: "whisper-small", displayName: String(localized: "Whisper Small"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Balanced accuracy and speed, multilingual."),
                  languages: String(localized: "Multilingual"), sizeMB: 466, quality: 4, speed: 4,
                  downloadURL: whisper("ggml-small.bin"), fileName: "ggml-small.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"),
        ModelInfo(id: "whisper-medium", displayName: String(localized: "Whisper Medium"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Strong accuracy, multilingual. Slower than Small."),
                  languages: String(localized: "Multilingual"), sizeMB: 1530, quality: 4, speed: 2,
                  downloadURL: whisper("ggml-medium.bin"), fileName: "ggml-medium.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"),
        ModelInfo(id: "whisper-large-v3-turbo-q5", displayName: String(localized: "Whisper Large v3 Turbo (Q5)"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Near-large accuracy, quantized for speed. Multilingual. Recommended download."),
                  languages: String(localized: "Multilingual"), sizeMB: 574, quality: 5, speed: 5, recommended: true,
                  downloadURL: whisper("ggml-large-v3-turbo-q5_0.bin"), fileName: "ggml-large-v3-turbo-q5_0.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
        ModelInfo(id: "whisper-large-v3-turbo-q8", displayName: String(localized: "Whisper Large v3 Turbo (Q8)"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Turbo model at higher-fidelity quantization. Great accuracy, still compact."),
                  languages: String(localized: "Multilingual"), sizeMB: 834, quality: 5, speed: 4,
                  downloadURL: whisper("ggml-large-v3-turbo-q8_0.bin"), fileName: "ggml-large-v3-turbo-q8_0.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1"),
        ModelInfo(id: "whisper-large-v3-turbo", displayName: String(localized: "Whisper Large v3 Turbo"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Full turbo model. High accuracy, multilingual, fast on Apple Silicon."),
                  languages: String(localized: "Multilingual"), sizeMB: 1560, quality: 5, speed: 3,
                  downloadURL: whisper("ggml-large-v3-turbo.bin"), fileName: "ggml-large-v3-turbo.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"),
        ModelInfo(id: "whisper-large-v3-q5", displayName: String(localized: "Whisper Large v3 (Q5)"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Full large-v3 accuracy, quantized to save space. Slower than Turbo."),
                  languages: String(localized: "Multilingual"), sizeMB: 1080, quality: 5, speed: 2,
                  downloadURL: whisper("ggml-large-v3-q5_0.bin"), fileName: "ggml-large-v3-q5_0.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1"),
        ModelInfo(id: "whisper-large-v3", displayName: String(localized: "Whisper Large v3"), provider: "OpenAI / whisper.cpp",
                  kind: .speech, summary: String(localized: "Highest accuracy, multilingual. Largest and slowest."),
                  languages: String(localized: "Multilingual"), sizeMB: 3100, quality: 5, speed: 1,
                  downloadURL: whisper("ggml-large-v3.bin"), fileName: "ggml-large-v3.bin",
                  runtime: .whisperCpp, license: "MIT", sha256: "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"),

        // MARK: Language - GGUF for the optional cleanup stage (llama.cpp)
        ModelInfo(id: "phi-3.5-mini-instruct-q4", displayName: String(localized: "Phi-3.5 Mini Instruct"), provider: "Microsoft / llama.cpp",
                  kind: .language, summary: String(localized: "The recommended cleanup model. MIT-licensed like Whisper, it follows rewrite instructions far more reliably than Apple Intelligence."),
                  languages: String(localized: "Multilingual"), sizeMB: 2390, quality: 5, speed: 3, recommended: true,
                  downloadURL: URL(string: "https://huggingface.co/bartowski/Phi-3.5-mini-instruct-GGUF/resolve/6d70da17e749a471ccb62ade694486011a75cda3/Phi-3.5-mini-instruct-Q4_K_M.gguf"),
                  fileName: "Phi-3.5-mini-instruct-Q4_K_M.gguf", runtime: .llamaCpp, license: "MIT", sha256: "e4165e3a71af97f1b4820da61079826d8752a2088e313af0c7d346796c38eff5"),
        ModelInfo(id: "llama-3.2-1b-instruct-q4", displayName: String(localized: "Llama 3.2 1B Instruct"), provider: "Meta / llama.cpp",
                  kind: .language, summary: String(localized: "Tiny, fast cleanup model. Alternative to Apple Intelligence."),
                  languages: String(localized: "Multilingual"), sizeMB: 808, quality: 3, speed: 5,
                  downloadURL: URL(string: "https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/067b946cf014b7c697f3654f621d577a3e3afd1c/Llama-3.2-1B-Instruct-Q4_K_M.gguf"),
                  fileName: "Llama-3.2-1B-Instruct-Q4_K_M.gguf", runtime: .llamaCpp, license: "Llama 3.2 Community", sha256: "6f85a640a97cf2bf5b8e764087b1e83da0fdb51d7c9fab7d0fece9385611df83"),
        ModelInfo(id: "llama-3.2-3b-instruct-q4", displayName: String(localized: "Llama 3.2 3B Instruct"), provider: "Meta / llama.cpp",
                  kind: .language, summary: String(localized: "Higher-quality cleanup and formatting. Larger, slower."),
                  languages: String(localized: "Multilingual"), sizeMB: 2020, quality: 4, speed: 3,
                  downloadURL: URL(string: "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/5ab33fa94d1d04e903623ae72c95d1696f09f9e8/Llama-3.2-3B-Instruct-Q4_K_M.gguf"),
                  fileName: "Llama-3.2-3B-Instruct-Q4_K_M.gguf", runtime: .llamaCpp, license: "Llama 3.2 Community", sha256: "6c1a2b41161032677be168d354123594c0e6e67d2b9227c84f296ad037c728ff"),
        ModelInfo(id: "qwen-2.5-3b-instruct-q4", displayName: String(localized: "Qwen 2.5 3B Instruct"), provider: "Alibaba / llama.cpp",
                  kind: .language, summary: String(localized: "Excellent multilingual cleanup, especially for non-English dictation."),
                  languages: String(localized: "Multilingual (29+)"), sizeMB: 1930, quality: 4, speed: 3,
                  downloadURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/7dabda4d13d513e3e842b20f0d435c732f172cbe/qwen2.5-3b-instruct-q4_k_m.gguf"),
                  fileName: "qwen2.5-3b-instruct-q4_k_m.gguf", runtime: .llamaCpp, license: "Qwen Research", sha256: "626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d"),
        ModelInfo(id: "qwen-2.5-1.5b-instruct-q4", displayName: String(localized: "Qwen 2.5 1.5B Instruct"), provider: "Alibaba / llama.cpp",
                  kind: .language, summary: String(localized: "Small and quick with strong multilingual coverage."),
                  languages: String(localized: "Multilingual (29+)"), sizeMB: 990, quality: 3, speed: 4,
                  downloadURL: URL(string: "https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/9eadc66189c7641e1ddd226b8267a9119b2ce2d4/Qwen2.5-1.5B-Instruct-Q4_K_M.gguf"),
                  fileName: "Qwen2.5-1.5B-Instruct-Q4_K_M.gguf", runtime: .llamaCpp, license: "Apache 2.0", sha256: "1adf0b11065d8ad2e8123ea110d1ec956dab4ab038eab665614adba04b6c3370"),
        ModelInfo(id: "gemma-2-2b-it-q4", displayName: String(localized: "Gemma 2 2B"), provider: "Google / llama.cpp",
                  kind: .language, summary: String(localized: "Balanced cleanup quality and speed."),
                  languages: String(localized: "Multilingual"), sizeMB: 1710, quality: 3, speed: 4,
                  downloadURL: URL(string: "https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/855f67caed130e1befc571b52bd181be2e858883/gemma-2-2b-it-Q4_K_M.gguf"),
                  fileName: "gemma-2-2b-it-Q4_K_M.gguf", runtime: .llamaCpp, license: "Gemma", sha256: "e0aee85060f168f0f2d8473d7ea41ce2f3230c1bc1374847505ea599288a7787"),
    ]
}
