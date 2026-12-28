//! Built-in matcher for what Docker and Ollama keep. Docker's data sits inside a virtual machine
//! and Ollama's models share files, so both are listed and removed with the tools' own commands.
//! Each item carries its exact command: never `docker … prune` (except for the build cache),
//! which removes whatever matches when it runs instead of what was reviewed.

use serde::Deserialize;
use std::net::{Ipv4Addr, TcpStream};
use std::path::Path;
use std::time::Duration;

use crate::cleanup::{find_tool, run_command};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolItem {
    pub kind: &'static ToolKind,
    pub name: String,
    pub bytes: u64,
    /// Run without a shell.
    pub command: Vec<String>,
}

#[derive(Debug, PartialEq, Eq)]
pub struct ToolKind {
    pub rule_id: &'static str,
    pub title: &'static str,
    pub tier: u8,
    pub explain: &'static str,
    pub rebuild: &'static str,
}

pub static BUILD_CACHE: ToolKind = ToolKind {
    rule_id: "docker.build-cache",
    title: "Docker build cache",
    tier: 2,
    explain: "Steps Docker kept from building images, so the next build is quicker.",
    rebuild: "Docker makes it again; the next build of each image takes longer.",
};
pub static IMAGE: ToolKind = ToolKind {
    rule_id: "docker.image",
    title: "Unused Docker images",
    tier: 2,
    explain: "Images that no container uses.",
    rebuild: "Docker downloads an image again when you need it. One you built yourself has to be built again.",
};
pub static CONTAINER: ToolKind = ToolKind {
    rule_id: "docker.container",
    title: "Stopped Docker containers",
    tier: 3,
    explain: "Containers that are not running, with the files changed inside them. Their volumes stay.",
    rebuild: "A new container starts from its image, without the changes made inside this one.",
};
pub static VOLUME: ToolKind = ToolKind {
    rule_id: "docker.volume",
    title: "Unused Docker volumes",
    tier: 3,
    explain: "Data containers saved, such as databases. No container uses these now, but a new one could.",
    rebuild: "There is no way to get a volume back.",
};
pub static OLLAMA_MODEL: ToolKind = ToolKind {
    rule_id: "ollama.model",
    title: "Ollama models",
    tier: 2,
    explain: "AI models Ollama runs on this Mac.",
    rebuild: "Ollama downloads a model again with `ollama pull`. One you made yourself with `ollama create` may not be available to download.",
};

/// What a tool holds, or why that can't be told.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Tool {
    NotInstalled,
    NotRunning,
    /// Not on this Mac, or its answer made no sense; the text says which.
    Unusable(String),
    Items(Vec<ToolItem>),
}

const LIST_TIMEOUT: Duration = Duration::from_secs(60);

fn words(w: &[&str]) -> Vec<String> {
    w.iter().map(|s| s.to_string()).collect()
}

// MARK: Docker

#[derive(Deserialize, Default)]
#[serde(rename_all = "PascalCase", default)]
struct Usage {
    images: Option<Vec<Image>>,
    containers: Option<Vec<Container>>,
    volumes: Option<Vec<Volume>>,
    build_cache: Option<Vec<Cache>>,
}

// Fields that decide whether something is in use have no default: if Docker stops sending one,
// the list fails instead of offering something in use.
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Image {
    #[serde(rename = "ID")]
    id: String,
    containers: String,
    unique_size: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Container {
    #[serde(rename = "ID")]
    id: String,
    names: String,
    state: String,
    size: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Volume {
    name: String,
    driver: String,
    links: String,
    size: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Cache {
    in_use: String,
    shared: String,
    size: String,
}

/// "584.6MB", "28.67kB" and Ollama's "6.0 GB"; 0 for anything else ("N/A").
fn size(s: &str) -> u64 {
    let s = s.trim();
    let digits = s
        .find(|c: char| !c.is_ascii_digit() && c != '.')
        .unwrap_or(s.len());
    let unit = match s[digits..].trim() {
        "B" => 1.0,
        "kB" | "KB" => 1e3,
        "MB" => 1e6,
        "GB" => 1e9,
        "TB" => 1e12,
        _ => return 0,
    };
    s[..digits].parse::<f64>().map_or(0, |n| (n * unit) as u64)
}

/// The first 12 characters of an ID, as Docker shows it.
fn short(id: &str) -> String {
    id.trim_start_matches("sha256:").chars().take(12).collect()
}

/// From `docker system df -v --format '{{json .}}'`: only what nothing uses, largest first in
/// each kind. `names` has an `ID|name:tag` line for every tag, from `docker image ls`. Every command names `context`, so it acts on the Docker that was listed.
pub fn parse_docker(output: &str, names: &str, context: &str) -> Result<Vec<ToolItem>, String> {
    // Only the first value: warnings follow it in the same text.
    let u: Usage = serde_json::Deserializer::from_str(output)
        .into_iter()
        .next()
        .ok_or("empty answer")?
        .map_err(|e| e.to_string())?;
    let docker = |args: &[&str], more: &[String]| {
        let mut c = words(&["docker", "--context", context]);
        c.extend(words(args));
        c.extend_from_slice(more);
        c
    };
    let mut out = Vec::new();

    let cache: Vec<Cache> = u.build_cache.unwrap_or_default();
    // Shared entries are also part of an image, so removing the cache alone doesn't free them.
    let bytes = cache
        .iter()
        .filter(|c| c.in_use == "false" && c.shared == "false")
        .map(|c| size(&c.size))
        .sum();
    if bytes > 0 {
        out.push(ToolItem {
            kind: &BUILD_CACHE,
            name: "Docker build cache".into(),
            bytes,
            command: docker(&["builder", "prune", "--all", "--force"], &[]),
        });
    }

    // The report shows one tag per image, but an image goes only when all its tags are named.
    let mut list: Vec<ToolItem> = Vec::new();
    for i in u.images.unwrap_or_default() {
        let mut tags: Vec<String> = Vec::new();
        let mut known = false;
        for (id, tag) in names.lines().filter_map(|l| l.split_once('|')) {
            if id == i.id {
                known = true;
                if !tag.contains("<none>") {
                    tags.push(tag.into());
                }
            }
        }
        let command = docker(
            &["image", "rm"],
            if tags.is_empty() {
                std::slice::from_ref(&i.id)
            } else {
                &tags
            },
        );
        if !known || i.containers != "0" || list.iter().any(|o| o.command == command) {
            continue;
        }
        list.push(ToolItem {
            kind: &IMAGE,
            name: if tags.is_empty() {
                format!("Untagged image {}", short(&i.id))
            } else {
                tags.join(", ")
            },
            bytes: size(&i.unique_size),
            command,
        });
    }

    list.extend(
        u.containers
            .unwrap_or_default()
            .into_iter()
            .filter(|c| ["exited", "created", "dead"].contains(&c.state.as_str()))
            .map(|c| ToolItem {
                kind: &CONTAINER,
                name: c.names,
                bytes: size(&c.size),
                command: docker(&["container", "rm"], &[c.id]),
            }),
    );
    list.extend(
        u.volumes
            .unwrap_or_default()
            .into_iter()
            .filter(|v| v.links == "0" && v.driver == "local" && size(&v.size) > 0)
            .map(|v| ToolItem {
                kind: &VOLUME,
                // Docker names a volume nobody named after 64 random characters.
                name: if v.name.len() == 64 && v.name.bytes().all(|b| b.is_ascii_hexdigit()) {
                    format!("Unnamed volume {}", short(&v.name))
                } else {
                    v.name.clone()
                },
                bytes: size(&v.size),
                command: docker(&["volume", "rm"], &[v.name]),
            }),
    );
    list.sort_by(|a, b| b.bytes.cmp(&a.bytes).then(a.name.cmp(&b.name)));
    out.extend(list);
    Ok(out)
}

/// The current context if it is on this Mac, from `docker context inspect`. A remote one is
/// refused: its volumes may be someone's server.
fn local_context(output: &str) -> Result<&str, String> {
    let line = output.lines().next().unwrap_or_default();
    match line.split_once('|') {
        Some((name, host)) if host.starts_with("unix://") && !name.is_empty() => Ok(name),
        Some((name, _)) => Err(format!(
            "Docker is set to another computer (context “{name}”). Tidemark only cleans this Mac."
        )),
        None => Err("Docker's answer could not be read.".into()),
    }
}

/// Asks the `docker` command. Never starts Docker.
pub fn docker(home: &Path) -> Tool {
    if find_tool("docker", home).is_none() {
        return Tool::NotInstalled;
    }
    let run = |args: &[&str]| run_command(&words(args), home, LIST_TIMEOUT);
    let r = run(&[
        "docker",
        "context",
        "inspect",
        "--format",
        "{{.Name}}|{{.Endpoints.docker.Host}}",
    ]);
    let context = match local_context(&r.output) {
        Ok(c) => c,
        Err(e) => return Tool::Unusable(e),
    };
    if !run(&["docker", "--context", context, "version"]).ok {
        return Tool::NotRunning;
    }
    let r = run(&[
        "docker",
        "--context",
        context,
        "system",
        "df",
        "-v",
        "--format",
        "{{json .}}",
    ]);
    if !r.ok {
        return Tool::Unusable(format!("Docker did not answer: {}", r.output));
    }
    let names = run(&[
        "docker",
        "--context",
        context,
        "image",
        "ls",
        "--all",
        "--no-trunc",
        "--format",
        "{{.ID}}|{{.Repository}}:{{.Tag}}",
    ]);
    if !names.ok {
        return Tool::Unusable(format!("Docker did not answer: {}", names.output));
    }
    parse_docker(&r.output, &names.output, context).map_or_else(
        |e| Tool::Unusable(format!("Docker's answer could not be read ({e}).")),
        Tool::Items,
    )
}

// MARK: Ollama

/// From `ollama list`: NAME, ID, SIZE (two words) and MODIFIED columns under a heading. Names with
/// one ID are the same model, whose space is freed only when all of them go: one item.
/// shortcut: different models can still share some files, so removing one may free less than shown.
pub fn parse_ollama(output: &str) -> Vec<ToolItem> {
    let mut models: Vec<(&str, Vec<&str>, u64)> = Vec::new();
    for l in output
        .lines()
        .skip_while(|l| !l.starts_with("NAME"))
        .skip(1)
    {
        let c: Vec<&str> = l.split_whitespace().collect();
        let [name, id, n, unit, ..] = c[..] else {
            continue;
        };
        // Cloud models show "-": nothing of them is on this Mac.
        let bytes = size(&format!("{n} {unit}"));
        if bytes == 0 || name.starts_with('-') {
            continue;
        }
        match models.iter_mut().find(|m| m.0 == id) {
            Some(m) => m.1.push(name),
            None => models.push((id, vec![name], bytes)),
        }
    }
    let mut out: Vec<ToolItem> = models
        .into_iter()
        .map(|(_, names, bytes)| ToolItem {
            kind: &OLLAMA_MODEL,
            name: names.join(", "),
            bytes,
            command: [words(&["ollama", "rm"]), words(&names)].concat(),
        })
        .collect();
    out.sort_by(|a, b| b.bytes.cmp(&a.bytes).then(a.name.cmp(&b.name)));
    out
}

/// Asks the `ollama` command, but only while Ollama is running: the command starts it otherwise.
/// shortcut: only Ollama's standard address on this Mac; read OLLAMA_HOST if people change it.
pub fn ollama(home: &Path) -> Tool {
    if find_tool("ollama", home).is_none() {
        return Tool::NotInstalled;
    }
    let address = (Ipv4Addr::LOCALHOST, 11434).into();
    if TcpStream::connect_timeout(&address, Duration::from_millis(500)).is_err() {
        return Tool::NotRunning;
    }
    let r = run_command(&words(&["ollama", "list"]), home, LIST_TIMEOUT);
    if r.ok {
        Tool::Items(parse_ollama(&r.output))
    } else {
        Tool::Unusable(format!("Ollama did not answer: {}", r.output))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Shapes copied from Docker 29's output, trimmed.
    const DF: &str = r#"{"Images":[
      {"Containers":"0","ID":"sha256:aaaaaaaaaaaabbbb","Repository":"api","Tag":"latest","Size":"700MB","SharedSize":"0B","UniqueSize":"584.6MB"},
      {"Containers":"0","ID":"sha256:9999","Repository":"unlisted","Tag":"1","Size":"1GB","SharedSize":"0B","UniqueSize":"1GB"},
      {"Containers":"0","ID":"sha256:ccccccccccccdddd","Repository":"<none>","Tag":"<none>","Size":"1GB","SharedSize":"0B","UniqueSize":"1.2GB"},
      {"Containers":"2","ID":"sha256:eeee","Repository":"used","Tag":"1","Size":"1GB","SharedSize":"0B","UniqueSize":"1GB"},
      {"Containers":"N/A","ID":"sha256:ffff","Repository":"unsure","Tag":"1","Size":"1GB","SharedSize":"0B","UniqueSize":"1GB"}],
    "Containers":[
      {"ID":"c1","Names":"old","State":"exited","Size":"28.67kB"},
      {"ID":"c2","Names":"live","State":"running","Size":"5MB"},
      {"ID":"c3","Names":"held","State":"paused","Size":"5MB"}],
    "Volumes":[
      {"Name":"db","Driver":"local","Links":"0","Size":"3MB"},
      {"Name":"cba40599a43bd168b5171d2811fce8ee9517c23ac1d4ffe20588527dd80c3891","Driver":"local","Links":"0","Size":"6.171MB"},
      {"Name":"busy","Driver":"local","Links":"1","Size":"9MB"},
      {"Name":"unsure","Driver":"local","Links":"N/A","Size":"9MB"},
      {"Name":"empty","Driver":"local","Links":"0","Size":"0B"}],
    "BuildCache":[
      {"ID":"b1","InUse":"false","Shared":"false","Size":"3.01MB"},
      {"ID":"b2","InUse":"false","Shared":"true","Size":"6.01MB"},
      {"ID":"b3","InUse":"true","Shared":"false","Size":"8MB"}]}
WARNING: something on stderr"#;
    const NAMES: &str = "sha256:aaaaaaaaaaaabbbb|api:latest\nsha256:aaaaaaaaaaaabbbb|api:v2\n\
        sha256:ccccccccccccdddd|<none>:<none>\nsha256:eeee|used:1\nsha256:ffff|unsure:1\nWARNING: x";

    #[test]
    fn docker_offers_only_what_nothing_uses() {
        let items = parse_docker(DF, NAMES, "ctx").unwrap();
        let got: Vec<(&str, &str, u64, String)> = items
            .iter()
            .map(|i| {
                assert_eq!(i.command[..3], ["docker", "--context", "ctx"]);
                (
                    i.kind.rule_id,
                    i.name.as_str(),
                    i.bytes,
                    i.command[3..].join(" "),
                )
            })
            .collect();
        let want = [
            (
                "docker.build-cache",
                "Docker build cache",
                3_010_000,
                "builder prune --all --force",
            ),
            (
                "docker.image",
                "Untagged image cccccccccccc",
                1_200_000_000,
                "image rm sha256:ccccccccccccdddd",
            ),
            (
                "docker.image",
                "api:latest, api:v2",
                584_600_000,
                "image rm api:latest api:v2",
            ),
            (
                "docker.volume",
                "Unnamed volume cba40599a43b",
                6_171_000,
                "volume rm cba40599a43bd168b5171d2811fce8ee9517c23ac1d4ffe20588527dd80c3891",
            ),
            ("docker.volume", "db", 3_000_000, "volume rm db"),
            ("docker.container", "old", 28_670, "container rm c1"),
        ]
        .map(|(a, b, c, d)| (a, b, c, d.to_string()));
        assert_eq!(got, want);
    }

    #[test]
    fn docker_answers_that_are_unclear_offer_nothing() {
        // The field that says whether a volume is in use is gone.
        let no_links = r#"{"Volumes":[{"Name":"db","Driver":"local","Size":"3MB"}]}"#;
        assert!(parse_docker(no_links, "", "ctx").is_err());
        assert!(parse_docker("", "", "ctx").is_err());
        assert_eq!(
            parse_docker(r#"{"Images":null,"BuildCache":[]}"#, "", "ctx"),
            Ok(vec![])
        );
    }

    #[test]
    fn only_a_docker_on_this_mac() {
        assert_eq!(
            local_context("desktop-linux|unix:///Users/me/.docker/run/docker.sock\nWARNING: x"),
            Ok("desktop-linux")
        );
        assert!(local_context("prod|ssh://root@server").is_err());
        assert!(local_context("prod|tcp://10.0.0.1:2376").is_err());
        assert!(local_context("").is_err());
    }

    #[test]
    fn ollama_models() {
        let items = parse_ollama(
            "Warning: something\nNAME                ID              SIZE      MODIFIED\n\
             tiny:latest         1a2b            637 MB    3 days ago\n\
             qwen2.5vl:7b        5ced39dfa4ba    6.0 GB    2 months ago\n\
             qwen2.5vl:latest    5ced39dfa4ba    6.0 GB    2 months ago\n\
             big:cloud           9f9f            -         2 days ago\n",
        );
        let got: Vec<(&str, u64)> = items.iter().map(|i| (i.name.as_str(), i.bytes)).collect();
        assert_eq!(
            got,
            [
                ("qwen2.5vl:7b, qwen2.5vl:latest", 6_000_000_000),
                ("tiny:latest", 637_000_000)
            ]
        );
        assert_eq!(
            items[0].command,
            ["ollama", "rm", "qwen2.5vl:7b", "qwen2.5vl:latest"]
        );
    }
}
