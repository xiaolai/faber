use criterion::{criterion_group, criterion_main, Criterion};
use review_anchor::{AnchorLocator, RationalTime};
use review_blade_abi::sniff_magic;
use review_shm::{B3tMerkleTree, SpscRing};
use std::hint::black_box;

fn bench_ring_and_seek(c: &mut Criterion) {
    let mut ring = SpscRing::new();
    let mut epoch = 0u64;
    c.bench_function("ring_commit_consume_cycle", |b| {
        b.iter(|| {
            epoch += 1;
            let ep = ring.advance_seek(black_box(epoch));
            let (_, slot) = ring.begin_write();
            slot.seek_epoch = ep;
            slot.artifact_sha256[0] = ep as u8;
            let act = ring.try_commit(black_box(120), black_box(2_000), ep);
            black_box(act);
            let (_, r) = ring.acquire_read();
            black_box(r.view_epoch);
        });
    });
}

fn bench_anchor_and_magic(c: &mut Criterion) {
    let ui = AnchorLocator::parse_uri("ui:macos:export@0.1,0.2,0.5,0.5#@e14").unwrap();
    let vid = AnchorLocator::parse_uri("video:v1:intro:1000/1000..9000/1000@30000/1001").unwrap();
    let q = RationalTime::new(3500, 1000).unwrap();
    c.bench_function("anchor_hit_test_rect", |b| {
        b.iter(|| black_box(ui.hit_test_rect_ppm(black_box(300_000), black_box(400_000))));
    });
    c.bench_function("anchor_hit_test_video_rational", |b| {
        b.iter(|| black_box(vid.hit_test_video_time(black_box(q))));
    });
    let pdf_poly = b"%PDF-1.7\n1 0 obj << >> endobj PK\x03\x04";
    c.bench_function("magic_sniff_polyglot", |b| {
        b.iter(|| black_box(sniff_magic(black_box(pdf_poly))));
    });
}

fn bench_b3t_merkle(c: &mut Criterion) {
    let data = vec![0x5Au8; 1024 * 1024];
    c.bench_function("b3t_merkle_tree_1mib", |b| {
        b.iter(|| black_box(B3tMerkleTree::build(black_box(&data))));
    });
}

criterion_group!(benches, bench_ring_and_seek, bench_anchor_and_magic, bench_b3t_merkle);
criterion_main!(benches);
