//! Seeded deterministic synthetic torture corpus generator (`--gen-corpus <seed>`).
//!
//! Emits synthetic adversarial fixtures across all 6 Universal Reviewer domains:
//! MD (long lines + `**` trap), XLSX (formula cycle + poisoned `<v>` + DDE marker),
//! PDF (cyclic xref + JS/URI markers), MusicXML (24 staves + volta/rubato),
//! glTF (valid + NaN fuzz variant), and OTIO (3 streams + `GOP=250` cliff metadata).

use crate::Rng;
use sha2::{Digest, Sha256};
use std::fs;
use std::io;
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CorpusMode {
    Smoke,
    Full,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CorpusFile {
    pub name: String,
    pub bytes: u64,
    pub sha256: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CorpusManifest {
    pub seed: u64,
    pub mode: &'static str,
    pub files: Vec<CorpusFile>,
}

fn sha256_hex(bytes: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(bytes);
    hex::encode(h.finalize())
}

fn write_artifact(dir: &Path, name: &str, data: &[u8]) -> io::Result<CorpusFile> {
    let path = dir.join(name);
    fs::write(&path, data)?;
    Ok(CorpusFile {
        name: name.to_string(),
        bytes: data.len() as u64,
        sha256: sha256_hex(data),
    })
}

pub fn generate_corpus(seed: u64, out_dir: &Path, mode: CorpusMode) -> io::Result<CorpusManifest> {
    fs::create_dir_all(out_dir)?;
    let mut rng = Rng::new(seed);
    let mut files = Vec::new();

    // 1. Markdown torture fixture (long line + `**` emphasis trap).
    let (md_target, star_reps, line_len) = match mode {
        CorpusMode::Smoke => (64 * 1024, 500, 4 * 1024),
        CorpusMode::Full => (100 * 1024 * 1024, 50_000, 500 * 1024),
    };
    let mut md = String::with_capacity(md_target.min(2 * 1024 * 1024));
    md.push_str("# Torture Markdown Fixture\n\n");
    for i in 0..star_reps {
        if i % 2 == 0 {
            md.push_str("**");
        } else {
            md.push('x');
        }
    }
    md.push('\n');
    while md.len() < line_len {
        md.push_str("long_unbroken_token_");
        md.push_str(&format!("{:08x}", rng.next_u64() as u32));
    }
    md.push('\n');
    while md.len() < md_target {
        let w = rng.next_u64();
        md.push_str(&format!("\n## Section {:08x}\nParagraph payload {w:016x}.\n", w as u32));
    }
    md.truncate(md_target);
    files.push(write_artifact(out_dir, "torture.md", md.as_bytes())?);

    // 2. XLSX synthetic sheet XML (formula cycle, poisoned `<v>`, DDE marker — inert text only).
    let rows = match mode {
        CorpusMode::Smoke => 200,
        CorpusMode::Full => 100_000,
    };
    let mut xlsx = String::new();
    xlsx.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<worksheet><sheetData>\n");
    xlsx.push_str("<row r=\"1\"><c r=\"A1\"><f>B1+1</f><v>0</v></c><c r=\"B1\"><f>A1+1</f><v>999999</v></c><c r=\"C1\" t=\"str\"><f>cmd|' /C echo DDE_BLOCKED'!A0</f><v>POISONED</v></c></row>\n");
    for r in 2..=rows {
        let v = rng.range(10_000);
        xlsx.push_str(&format!(
            "<row r=\"{r}\"><c r=\"A{r}\"><v>{v}</v></c><c r=\"B{r}\"><f>SUMIFS(A1:A{r},A1:A{r},\"&gt;0\")</f><v>{}</v></c></row>\n",
            v + 1
        ));
    }
    xlsx.push_str("</sheetData></worksheet>\n");
    files.push(write_artifact(out_dir, "torture-xlsx-sheet1.xml", xlsx.as_bytes())?);

    // 3. PDF synthetic torture fixture (cyclic xref + JS/URI markers).
    let pages = match mode {
        CorpusMode::Smoke => 16,
        CorpusMode::Full => 500,
    };
    let mut pdf = String::from("%PDF-1.7\n1 0 obj << /Type /Catalog /Pages 2 0 R /OpenAction << /S /JavaScript /JS (app.alert('blocked')) >> >> endobj\n");
    pdf.push_str("2 0 obj << /Type /Pages /Count ");
    pdf.push_str(&pages.to_string());
    pdf.push_str(" /Kids [");
    for i in 0..pages {
        if i > 0 {
            pdf.push(' ');
        }
        pdf.push_str(&format!("{} 0 R", 3 + i));
    }
    pdf.push_str("] >> endobj\n");
    for i in 0..pages {
        pdf.push_str(&format!(
            "{} 0 obj << /Type /Page /Parent 2 0 R /Annots [<< /A << /S /URI /URI (https://example.invalid/{seed}/{i}) >> >>] >> endobj\n",
            3 + i
        ));
    }
    pdf.push_str("xref\n0 1\n0000000000 65535 f \ntrailer << /Size 1 /Root 1 0 R /Prev 1 >>\nstartxref\n0\n%%EOF\n");
    files.push(write_artifact(out_dir, "torture.pdf", pdf.as_bytes())?);

    // 4. MusicXML synthetic score (24 staves, volta/rubato markers).
    let bars = match mode {
        CorpusMode::Smoke => 16,
        CorpusMode::Full => 500,
    };
    let mut mxml = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<score-partwise version=\"4.0\"><part-list>");
    for p in 1..=24 {
        mxml.push_str(&format!("<score-part id=\"P{p}\"><part-name>Staff {p}</part-name></score-part>"));
    }
    mxml.push_str("</part-list><part id=\"P1\">");
    for m in 1..=bars {
        let tempo = 96 + (rng.range(48) as u32);
        mxml.push_str(&format!(
            "<measure number=\"{m}\"><direction><sound tempo=\"{tempo}\"/></direction><note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration></note></measure>"
        ));
    }
    mxml.push_str("</part></score-partwise>\n");
    files.push(write_artifact(out_dir, "torture.musicxml", mxml.as_bytes())?);

    // 5. glTF valid + fuzz NaN variant.
    let tris = match mode {
        CorpusMode::Smoke => 128,
        CorpusMode::Full => 16_384,
    };
    let gltf_ok = serde_json::json!({
        "asset": { "version": "2.0", "generator": "faber-review-bench" },
        "extras": { "seed": seed, "syntheticTriangles": tris, "textures": ["bc7_4k_0", "bc7_4k_1", "bc7_4k_2", "bc7_4k_3"] },
        "nodes": [{ "name": "HeroMesh", "translation": [0.0, 0.0, 0.0] }]
    });
    files.push(write_artifact(
        out_dir,
        "torture.gltf",
        serde_json::to_vec_pretty(&gltf_ok).unwrap().as_slice(),
    )?);
    let gltf_nan = format!(
        "{{\"asset\":{{\"version\":\"2.0\"}},\"nodes\":[{{\"name\":\"FuzzNaN\",\"translation\":[NaN,Infinity,-0.0],\"seed\":{seed}}}]}}\n"
    );
    files.push(write_artifact(out_dir, "torture-nan.gltf", gltf_nan.as_bytes())?);

    // 6. OTIO synthetic timeline (3 streams, GOP=250 cliff metadata).
    let otio = serde_json::json!({
        "OTIO_SCHEMA": "Timeline.1",
        "name": format!("torture-{seed}"),
        "metadata": { "seed": seed, "gop": 250, "streams": 3, "pixelFormat": "P010_422" },
        "tracks": {
            "OTIO_SCHEMA": "Stack.1",
            "children": [
                { "OTIO_SCHEMA": "Track.1", "name": "v1", "metadata": { "fps": "60/1" } },
                { "OTIO_SCHEMA": "Track.1", "name": "v2", "metadata": { "fps": "60/1" } },
                { "OTIO_SCHEMA": "Track.1", "name": "a1", "metadata": { "sampleRate": 48000 } }
            ]
        }
    });
    files.push(write_artifact(
        out_dir,
        "torture.otio",
        serde_json::to_vec_pretty(&otio).unwrap().as_slice(),
    )?);

    let mode_str = match mode {
        CorpusMode::Smoke => "smoke",
        CorpusMode::Full => "full",
    };
    let manifest_json = serde_json::json!({
        "seed": seed,
        "mode": mode_str,
        "files": files.iter().map(|f| serde_json::json!({
            "name": f.name,
            "bytes": f.bytes,
            "sha256": f.sha256
        })).collect::<Vec<_>>()
    });
    fs::write(
        out_dir.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest_json).unwrap(),
    )?;

    Ok(CorpusManifest {
        seed,
        mode: mode_str,
        files,
    })
}
