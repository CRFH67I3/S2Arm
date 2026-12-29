// S2Arm：补丁 0014「开通状态按源自报身份分开」的检查（tools/plumesign_build.py 编之前跑）。
// -29004 根因（#3416）：远端 anisette 源换了后端机器（自报 <MacBookPro13,3> → <Mac15,7>），玩家数据目录里在旧后端上开通的
// 状态文件名不变、被原样复用，苹果判环境不匹配回 SRP -29004。核：
// ① 源自报身份变了 → 状态文件名变（换后端即重新开通，不复用旧状态）；同一源身份名字固定（不会每次重新开通）
// ② 文件名里本机身份、源主机照旧分开（默认源与备用源不混）
// ③ 0013 的「有没有状态 / 清状态」认这个源 + 本机身份下任何源身份的状态文件，不动别的源的
use omnisette::identity::identity_tag;
use omnisette::*;

fn main() {
    let mut bad = Vec::new();
    let mut ok = |cond: bool, what: &str| { println!("{} {what}", if cond { "✓" } else { "✗" }); if !cond { bad.push(what.to_string()); } };
    let ua = "akd/1.0 CFNetwork/1494.0.7 Darwin/23.4.0";
    let old = source_tag("<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", ua);
    let new = source_tag("<Mac15,7> <macOS;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", ua);

    // ①
    ok(old.len() == 8 && new.len() == 8 && old != new, "① 源自报身份变 → 源指纹变");
    ok(state_file_name(DEFAULT_ANISETTE_URL_V3, &old) != state_file_name(DEFAULT_ANISETTE_URL_V3, &new), "① 源换后端 → 状态文件名变（重新开通）");
    ok(source_tag("<Mac15,7> <macOS;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", ua) == new, "① 同一源身份指纹固定");
    ok(source_tag("<Mac15,7> <macOS;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", "akd/1.0 CFNetwork/9999") != new, "① 源 User-Agent 变也算换后端");

    // ②
    let d = state_file_name(DEFAULT_ANISETTE_URL_V3, &new);
    let f = state_file_name(FALLBACK_ANISETTE_URL_V3, &new);
    ok(d.contains(&identity_tag()) && f.contains(&identity_tag()), "② 本机身份指纹仍在文件名里");
    ok(d != f && d.starts_with(&state_file_prefix(DEFAULT_ANISETTE_URL_V3)) && !f.starts_with(&state_file_prefix(DEFAULT_ANISETTE_URL_V3)), "② 默认源与备用源分开");

    // ③
    let dir = std::env::temp_dir().join(format!("s2a-source-state-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let config = AnisetteConfiguration::new().set_configuration_path(dir.clone());
    ok(!config.has_provisioning_state_v3(), "③ 空目录 → 没有状态");
    std::fs::write(dir.join(state_file_name(DEFAULT_ANISETTE_URL_V3, &old)), b"old").unwrap();
    std::fs::write(dir.join(state_file_name(DEFAULT_ANISETTE_URL_V3, &new)), b"new").unwrap();
    std::fs::write(dir.join(state_file_name(FALLBACK_ANISETTE_URL_V3, &new)), b"fallback").unwrap();
    std::fs::write(dir.join(format!("state-{}.plist", identity_tag())), b"s2a9").unwrap();
    ok(config.has_provisioning_state_v3(), "③ 有本源状态（任一源身份）→ 认得");
    ok(config.reset_provisioning_state_v3(), "③ 清本源状态 → 返回删过");
    ok(!dir.join(state_file_name(DEFAULT_ANISETTE_URL_V3, &old)).exists() && !dir.join(state_file_name(DEFAULT_ANISETTE_URL_V3, &new)).exists(), "③ 本源两份（旧后端、新后端）都删");
    ok(dir.join(state_file_name(FALLBACK_ANISETTE_URL_V3, &new)).exists(), "③ 备用源的状态不动");
    ok(!config.has_provisioning_state_v3(), "③ 清完 → 没有本源状态");
    let _ = std::fs::remove_dir_all(&dir);

    if !bad.is_empty() { eprintln!("✗ 源身份状态检查：{} 项不通", bad.len()); std::process::exit(1); }
    println!("✓ 源身份状态检查全部通过（11 项）");
}
