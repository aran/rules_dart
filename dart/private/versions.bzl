"""Dart SDK release versions and the SHA-256 checksums of what each fetches."""

visibility("//dart/...")

TOOL_VERSIONS = {
    "3.14.3": {
        "macos-arm64": "882db27e5f76ab2f7a40dee36884543bd6a5a26bf85d355387ff25ab74ee7844",
        "macos-x64": "13bc4393aa43429b98ba55aad0733bd4d71f2229d3e5db4b9c00988d312e62f5",
        "linux-x64": "648ebde962aab334099dcb5f9bbbce7c58e7b89a343ae8b28290c9723bfabe02",
        "linux-arm64": "d461797668f5445d28ef31f2d500ad851498ddef75a180cb3deca5e7a2df6e9a",
        "windows-x64": "a8928d3f81fe5cb6eb5ef6769a9576b944f5ae0d5a25245d31c1e53dde58c12a",
        "windows-arm64": "57a47beca98433d1714624ccf0734738d1ed2bba38f26c4d1694bcae790eed23",
    },
    "3.14.1": {
        "macos-arm64": "b670699f921bf307c3f2754b56349863ee9b2878661bcd446b50b90296e11311",
        "macos-x64": "3d440c968d4c1bb21c6d57eb1e3e364cea687899daef46b7cc99f07d328caaae",
        "linux-x64": "759bed01e0aeb50e1a0b0a19474ba5c80c6087ce1d37b3214e475c81a44430e8",
        "linux-arm64": "c6e5581d478ac43ecf7d7028798b1bd10aef509f5e351184c755ec7eeeb1bea9",
        "windows-x64": "fb2550f71e3408f2a69ff6ee29573f341991a927f8bc9ad0601dd3c9b19945c8",
        "windows-arm64": "aca7650ed190f87446930893fa84442d90b5039d0b7e06e21318ed0cf7ddaddb",
    },
}

# The files `dart compile exe|aot-snapshot --target-os` fetches into its
# `sdk_cache` for a cross target, by archive basename: each `CROSS_TARGETS`
# pair's `gen_snapshot_{host}_{target}`, and each target's
# `dartaotruntime_{target}`. `dart_cross_tools` fetches them instead, so the
# compile action needs no network.
CROSS_TOOL_VERSIONS = {
    "3.14.3": {
        "dartaotruntime_linux_arm": "7c43d868b0f4ac4518ff7b10a7068006f001268a381f9d72a2946e9dafec40f5",
        "dartaotruntime_linux_arm64": "d99e28879ea78b878b50a7f0ca067c313760ad1d87556b5e169b3e8614cbe5a7",
        "dartaotruntime_linux_riscv64": "afca5a5159689d542bbc53eed5ecd74679220176a87d7c2d656621f7698f02bd",
        "dartaotruntime_linux_x64": "993b93e17ab75755e9d750dd317382537bec3e990bc68221132ad9178ee2bd35",
        "gen_snapshot_linux_arm64_linux_arm": "6a07302014f3955e002e9c33d2e4f00b22c80006f3b9a8e1dab64467c0b38710",
        "gen_snapshot_linux_arm64_linux_riscv64": "cfea088314d96a6b569ffb9d66ace4b165a05cae424913fcc8a6e9201e03d42a",
        "gen_snapshot_linux_arm64_linux_x64": "dd8d75dec099d1538facac7662dcdb1e07e47cb380415fc2eea9f2a25d2fe4ea",
        "gen_snapshot_linux_x64_linux_arm": "39e0b6f6c2ba6f734c750bf597d49e49b63a9552f0ac345c2f8db82b2471dc80",
        "gen_snapshot_linux_x64_linux_arm64": "3834a3b033e58a7d7c7a9e6c5d3d58e86b5ee3e482e8497d00f100d3112e0d41",
        "gen_snapshot_linux_x64_linux_riscv64": "943d5799941da48f442db82846e4c6aa41a7a19fe3aeedfc066b554b9149d337",
        "gen_snapshot_macos_arm64_linux_arm": "589028aa1852666eae4762a2309fd6f6303a7e80d76b070c6e5d8b0ecfe139f3",
        "gen_snapshot_macos_arm64_linux_arm64": "5233ed044e982fa7a2cfac49557e5f6493bdc62f4a2127753616f2b2fd5102d9",
        "gen_snapshot_macos_arm64_linux_riscv64": "e437980e28bd6e914820bbeb8042df8ea8f4cb6fe305abc51474aa8639653f4d",
        "gen_snapshot_macos_arm64_linux_x64": "a8f01bd0ed65c71c85a94b1287c234601259d90d853ff8c69afad67d46d5031b",
        "gen_snapshot_macos_x64_linux_arm": "2fdef58cc819ea94983ac522f0cebe1097b023054ce152c2a49e1ef572788255",
        "gen_snapshot_macos_x64_linux_arm64": "e6b66f6b6c8c08c6665dd7e2259070b97d17c3aaf1b19b0d9545d2edb5889e72",
        "gen_snapshot_macos_x64_linux_riscv64": "84e0eac000f8abf7ca93e531bd1e6605bc589daad4b93f50c6237627994d60db",
        "gen_snapshot_macos_x64_linux_x64": "c8afb55fe191e8bf81e869055678b7e530d245ec740f82fd4a5c710584ed0321",
        "gen_snapshot_windows_arm64_linux_arm.exe": "3d7b7e6fb905f7747d4e47429cb1f70ed27a140353bf768ed3c0c9adabea4033",
        "gen_snapshot_windows_arm64_linux_arm64.exe": "c77fddff91a97c808de128bfdf1b5d972f6a16de8abff977a46dcb14b9ec6513",
        "gen_snapshot_windows_arm64_linux_riscv64.exe": "5cc541af4516d8e2fed3f19653e78ed6ab9d2b2335b960a157a5ef90fa80d078",
        "gen_snapshot_windows_arm64_linux_x64.exe": "a7dd538d6282cc51a2ff8faa394f4ed8c92a92f283a123beec70248a6db3e601",
        "gen_snapshot_windows_x64_linux_arm.exe": "eaeb5beaa4823270bceed81d452d715863c1e39076ee44758c4ff9cf3ee975bf",
        "gen_snapshot_windows_x64_linux_arm64.exe": "a07ecd36699d450ba87fc6db966253cf1c5d4079c6ab58f71af559dfd18135f8",
        "gen_snapshot_windows_x64_linux_riscv64.exe": "92017714b4947cee067529f1e671c1bdcd2c1d91812884672a3189ce60a23d26",
        "gen_snapshot_windows_x64_linux_x64.exe": "7eb375246320bdcb1bac1fb8e7351c39174ca95e774c1cba9441bf5d1e3a5af7",
    },
    "3.14.1": {
        "dartaotruntime_linux_arm": "23bf32f07994a6edfa6f7862cd2181e657d67385e2cfcb5b0a9936e11269d0c9",
        "dartaotruntime_linux_arm64": "8e5309510570275424eafccf3e5686626eeee475649a7c31844e1b391e9d4579",
        "dartaotruntime_linux_riscv64": "11d7913fd402d1306fbac7a4fac1481d7dd6d4ee33c9be14bb477b3f0a27cb6b",
        "dartaotruntime_linux_x64": "39597552b13d642c5b8661dd16b2f2cef4ca54492d125a69df9ef20a9a7bc2db",
        "gen_snapshot_linux_arm64_linux_arm": "da372f7d4091b3363f13fdf20205ace55fba4fc10d99d92e0dead8f39da16de8",
        "gen_snapshot_linux_arm64_linux_riscv64": "226564dafc1151354171e8378d510b4b81abb6d55842a18d799cc50cc6ad320d",
        "gen_snapshot_linux_arm64_linux_x64": "6892d89852c30ba63f6b03580603817a590d7e982e52371ec7c2f931971228e5",
        "gen_snapshot_linux_x64_linux_arm": "337846ae8118ff4d05f8871f1fb582f472c0e7ba1f5e0cd59066ce8b01b01b34",
        "gen_snapshot_linux_x64_linux_arm64": "2916b009305a7a3a60acb9c6a36dc27071eeaa7a47797ebbaa69442f52715219",
        "gen_snapshot_linux_x64_linux_riscv64": "14005575483ca5811fbc4f5e21c6861771dff7365e993cf90916af2760c638b1",
        "gen_snapshot_macos_arm64_linux_arm": "867897ac14b16e6dc89aa65a9bfaf5e0ab85a61981bbfaca0103ed06f1de2f9f",
        "gen_snapshot_macos_arm64_linux_arm64": "1c7b4013028e385f1a2fe8b39750b341cf021868a452994b94e6886fb21d744f",
        "gen_snapshot_macos_arm64_linux_riscv64": "84025f8b977b4c5e144506d75798e937a0e053efb24eba0fce110b12bb1c1ecc",
        "gen_snapshot_macos_arm64_linux_x64": "37f3d6bd79ebf5829cdac95a80bac4210352752d37ea33593456e51167a9aca5",
        "gen_snapshot_macos_x64_linux_arm": "e6e006fec0215be75936ca65be36aacd8e537299efe7fd3c925e1a55ea9f6ddd",
        "gen_snapshot_macos_x64_linux_arm64": "75a16982b288c84c1694d1a7a32be5620c349ec4b5aba71625553a529e773af3",
        "gen_snapshot_macos_x64_linux_riscv64": "947fc674d573519a0f1c08ce495f7bf67253d409e64856904d189495966d857f",
        "gen_snapshot_macos_x64_linux_x64": "5535a45e1f724b7a10a6fe6ad0145aaea935316d561774c9cb3127c5339a6768",
        "gen_snapshot_windows_arm64_linux_arm.exe": "4e5e6817e055bf0e27f96ec394a6e452fcbeb42277e4f91e3399f77ff333d1de",
        "gen_snapshot_windows_arm64_linux_arm64.exe": "6143087fa872d4c302992ace18b3bd3fc49b4f25a8db9ceb5b2a3f93180e198e",
        "gen_snapshot_windows_arm64_linux_riscv64.exe": "19f303f5cc9b9f122b3a1361bf6e3b6e36ae939d0c25779230167442a473052f",
        "gen_snapshot_windows_arm64_linux_x64.exe": "dff6e23dbfd608a240f33ed7efc71e8295a79f4b648b5b9123c9dc6d1d255aa0",
        "gen_snapshot_windows_x64_linux_arm.exe": "d826ddf93461def60c404bd16a36555336a8078986c1af5e7274bf24bfe86876",
        "gen_snapshot_windows_x64_linux_arm64.exe": "6eeb4ea3c44249c99eeacff224507d900d1ba2b04a07ac0a81416fe863e09375",
        "gen_snapshot_windows_x64_linux_riscv64.exe": "6a2bcba6156aadc4a559af9a8d2ef1532a985d0693208bb3cf97d5066aa69e6f",
        "gen_snapshot_windows_x64_linux_x64.exe": "59f67aaa70808c9df2e1d223001f4342ea2441d342a0323f4c17c24d1f3245b1",
    },
}

# The SHA-256 of each version's source archive, GitHub's tarball of the SDK's
# release tag (https://github.com/dart-lang/sdk/archive/refs/tags/<version>.tar.gz),
# from which `dart_kernel_source` builds the outline stripper on that SDK's own
# `pkg/kernel`.
SOURCE_VERSIONS = {
    "3.14.3": "8605ac66073237f8cb1269822c99a87e8d7d5c1253c60bc58f7780703699ba78",
    "3.14.1": "eb16c29569bc8ebe9e88add7387cbc2d7dcfb0e0edec855b8b758575c0a7c4cc",
}
