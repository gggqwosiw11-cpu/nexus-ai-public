# Nexus AI

Nexus AI is a SwiftUI chat workspace for iPhone. It supports direct API access for OpenAI, Anthropic, Gemini, and OpenAI-compatible custom providers. Claude and Gemini also support a manual handoff to their official apps or websites. Conversations and credentials are stored locally.

## Get the standard IPA

Download **NexusAI-IPA** from a successful [iOS workflow run](https://github.com/gggqwosiw11-cpu/nexus-ai-public/actions). Extract the ZIP and open the IPA in TrollStore on a supported iPhone.

## Build from source

Use macOS and Xcode 26.3. The standard IPA targets iOS 16.0 and arm64. ChatGPT plan usage is disabled in this build.

```bash
bash scripts/build-ipa.sh
cd build
shasum -a 256 -c NexusAI.ipa.sha256
```

[Third-party notices](NexusAI/Resources/ThirdPartyNotices.txt) lists dependencies and their license terms.