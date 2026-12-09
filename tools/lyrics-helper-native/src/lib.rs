use lyrics_helper::{
    LyricsTypes, fetch_lyrics, generate_string,
    helpers::chinese_helper::to_simplified,
    parse, parse_auto,
    searchers::{
        Searchers,
        amll_ttml_db::AmllTtmlDbSearcher,
        qq_music::QQMusicSearcher,
        search_result::{SearchResult, split_artists},
        searcher::Searcher,
        soda_music::SodaMusicSearcher,
    },
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    ffi::{CString, c_char},
    slice,
    sync::{
        Arc, LazyLock, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    runtime::Runtime,
    task::{JoinHandle, JoinSet},
    time::timeout,
};
use unicode_normalization::UnicodeNormalization;

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Identity {
    title: String,
    artist: String,
    translated_base: Option<String>,
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Query {
    identities: Vec<Identity>,
    duration_ms: Option<i32>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Hit {
    source: &'static str,
    title: String,
    artist: String,
    duration_ms: Option<i32>,
    lrc: String,
}

struct Job {
    result: Arc<Mutex<Option<String>>>,
    handle: JoinHandle<()>,
}

static RUNTIME: LazyLock<Option<Runtime>> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .ok()
});
static JOBS: LazyLock<Mutex<HashMap<u64, Job>>> = LazyLock::new(|| Mutex::new(HashMap::new()));
static NEXT: AtomicU64 = AtomicU64::new(1);

/// Start a device-local network search. The caller's buffer is copied before returning.
///
/// # Safety
/// `data` must be readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn nr_lyrics_start(data: *const u8, len: usize) -> u64 {
    if data.is_null() || !(1..=2_048).contains(&len) {
        return 0;
    }
    let bytes = unsafe { slice::from_raw_parts(data, len) };
    let Ok(query) = serde_json::from_slice::<Query>(bytes) else {
        return 0;
    };
    if !valid(&query) {
        return 0;
    }
    let Some(runtime) = RUNTIME.as_ref() else {
        return 0;
    };
    let Ok(mut jobs) = JOBS.lock() else {
        return 0;
    };
    if jobs.len() >= 4 {
        return 0;
    }
    let token = NEXT.fetch_add(1, Ordering::Relaxed);
    let result = Arc::new(Mutex::new(None));
    let sink = Arc::clone(&result);
    let handle = runtime.spawn(async move {
        let text = timeout(Duration::from_secs(7), search(query))
            .await
            .ok()
            .flatten()
            .and_then(|hit| serde_json::to_string(&hit).ok())
            .unwrap_or_default();
        if let Ok(mut slot) = sink.lock() {
            *slot = Some(text);
        }
    });
    jobs.insert(token, Job { result, handle });
    token
}

/// Null means pending or unknown; empty text means finished without a hit.
/// Non-null pointers belong to Rust; callers must use nr_lyrics_free exactly once.
#[unsafe(no_mangle)]
pub extern "C" fn nr_lyrics_poll(token: u64) -> *mut c_char {
    let Ok(mut jobs) = JOBS.lock() else {
        return std::ptr::null_mut();
    };
    let value = jobs
        .get(&token)
        .and_then(|job| job.result.lock().ok()?.take());
    let Some(value) = value else {
        return std::ptr::null_mut();
    };
    jobs.remove(&token);
    CString::new(value).map_or(std::ptr::null_mut(), CString::into_raw)
}

#[unsafe(no_mangle)]
pub extern "C" fn nr_lyrics_cancel(token: u64) {
    if let Ok(mut jobs) = JOBS.lock() {
        if let Some(job) = jobs.remove(&token) {
            job.handle.abort();
        }
    }
}

/// # Safety
/// `value` must be null or a still-owned pointer from nr_lyrics_poll.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn nr_lyrics_free(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}

fn valid(query: &Query) -> bool {
    let text = |value: &str| {
        (1..=100).contains(&value.trim().chars().count()) && !value.chars().any(char::is_control)
    };
    (1..=2).contains(&query.identities.len())
        && query.identities.iter().all(|i| {
            text(&i.title) && text(&i.artist) && i.translated_base.as_deref().is_none_or(text)
        })
        && query
            .duration_ms
            .is_none_or(|d| (1..=3_600_000).contains(&d))
}

async fn search(query: Query) -> Option<Hit> {
    // Default: QQ Music, Soda Music and AMLL. No credentials or LRCLIB.
    // No cross-provider retry when an individual upstream rejects a request.
    let mut pending = JoinSet::new();
    for provider in [
        Searchers::QQMusic,
        Searchers::SodaMusic,
        Searchers::AmllTtmlDb,
    ] {
        let query = query.clone();
        pending.spawn(async move { from_provider(provider, &query).await });
    }
    while let Some(result) = pending.join_next().await {
        if let Ok(Some(hit)) = result {
            return Some(hit);
        } // Drop aborts the remaining requests.
    }
    None
}

async fn from_provider(provider: Searchers, query: &Query) -> Option<Hit> {
    let (searcher, source): (Box<dyn Searcher + Send + Sync>, _) = match provider {
        Searchers::QQMusic => (Box::new(QQMusicSearcher), "qq"),
        Searchers::SodaMusic => (Box::new(SodaMusicSearcher), "soda"),
        Searchers::AmllTtmlDb => (Box::new(AmllTtmlDbSearcher), "amll"),
        _ => return None,
    };
    let mut keywords = Vec::new();
    for i in &query.identities {
        for title in [Some(i.title.as_str()), i.translated_base.as_deref()]
            .into_iter()
            .flatten()
        {
            let q = format!("{title} {}", i.artist);
            if !keywords.contains(&q) {
                keywords.push(q);
            }
        }
    }
    let mut attempted = HashSet::new();
    for word in keywords.into_iter().take(3) {
        let candidates = searcher.search_for_results_str(&word).await.ok()?;
        let mut matches: Vec<_> = candidates
            .into_iter()
            .take(40)
            .filter_map(|candidate| rank(&candidate, query).map(|rank| (rank, candidate)))
            .collect();
        matches.sort_by_key(|(rank, _)| *rank);
        if query.duration_ms.is_none() {
            let mut durations = matches.iter().filter_map(|(_, c)| c.duration_ms);
            if let Some(first) = durations.next() {
                let (min, max) = durations.fold((first, first), |(a, b), d| (a.min(d), b.max(d)));
                if max - min > 3_000 {
                    continue;
                }
            }
        }
        for (_, candidate) in matches {
            if attempted.len() == 2 {
                return None;
            }
            if !attempted.insert(candidate.id.clone()) {
                continue;
            }
            let Ok(Some(fetched)) = fetch_lyrics(&candidate).await else {
                continue;
            };
            for original in fetched.originals {
                if let Some(lrc) = line_lrc(&original, candidate.duration_ms.or(query.duration_ms))
                {
                    return Some(Hit {
                        source,
                        title: candidate.title,
                        artist: candidate.artists.join(" / "),
                        duration_ms: candidate.duration_ms,
                        lrc,
                    });
                }
            }
        }
    }
    None
}

fn key(text: &str) -> String {
    // Preserve recording labels such as "Live", "粤语版" and years.
    let folded: String = text.nfkc().flat_map(char::to_lowercase).collect();
    to_simplified(&folded)
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect()
}

fn rank(candidate: &SearchResult, query: &Query) -> Option<(u8, i32)> {
    if candidate
        .duration_ms
        .is_some_and(|d| !(1..=3_600_000).contains(&d))
    {
        return None;
    }
    let delta = match (candidate.duration_ms, query.duration_ms) {
        (Some(a), Some(b)) if (a - b).abs() <= 3_000 => (a - b).abs(),
        (Some(_), Some(_)) => return None,
        (None, _) if candidate.searcher_type != Searchers::AmllTtmlDb => return None,
        _ => 0,
    };
    let title = key(&candidate.title);
    let artists: Vec<_> = candidate
        .artists
        .iter()
        .map(|a| key(a))
        .filter(|a| !a.is_empty())
        .collect();
    if title.is_empty() || artists.is_empty() {
        return None;
    }
    query
        .identities
        .iter()
        .filter_map(|i| {
            let credit = key(&i.artist);
            if credit.is_empty() {
                return None;
            }
            let mut requested: Vec<_> = split_artists(&i.artist).iter().map(|a| key(a)).collect();
            let mut returned = artists.clone();
            requested.sort();
            returned.sort();
            if credit != artists.concat() && requested != returned {
                return None;
            }
            if title == key(&i.title) {
                Some((0, delta))
            } else if i
                .translated_base
                .as_deref()
                .is_some_and(|base| title == key(base))
            {
                Some((1, delta))
            } else {
                None
            }
        })
        .min()
}

fn line_lrc(raw: &lyrics_helper::RawLyric, duration_ms: Option<i32>) -> Option<String> {
    if raw.text.len() > 262_144 {
        return None;
    }
    let parsed = parse(&raw.text, raw.raw_type).or_else(|| parse_auto(&raw.text))?;
    let result = generate_string(&parsed, LyricsTypes::Lrc)?;
    if result.len() > 262_144 {
        return None;
    }
    let timings: Vec<_> = result
        .lines()
        .filter_map(|line| {
            let (tag, body) = line.strip_prefix('[')?.split_once(']')?;
            if body.trim().is_empty() {
                return None;
            }
            let (min, sec) = tag.split_once(':')?;
            let m = min.parse::<u16>().ok()?;
            let s = sec.replace(':', ".").parse::<f64>().ok()?;
            if !(0.0..60.0).contains(&s) {
                return None;
            }
            Some(f64::from(m) * 60.0 + s)
        })
        .collect();
    if timings.len() < 2 || !timings.iter().any(|time| *time != timings[0]) {
        return None;
    }
    if let Some(duration) = duration_ms {
        if timings
            .iter()
            .any(|time| *time > f64::from(duration) / 1_000.0 + 5.0)
        {
            return None;
        }
    }
    Some(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lyrics_helper::{LyricsRawTypes, RawLyric};

    #[test]
    fn rejects_wrong_artist_recording_and_duration() {
        let q = Query {
            identities: vec![Identity {
                title: "21克博物馆 (Full of Empty)".into(),
                artist: "门尼".into(),
                translated_base: Some("21克博物馆".into()),
            }],
            duration_ms: Some(261_000),
        };
        let make = |title: &str, artist: &str, duration| {
            SearchResult::new(
                Searchers::QQMusic,
                title.into(),
                vec![artist.into()],
                String::new(),
                Some(duration),
                "id".into(),
            )
        };
        assert_eq!(
            rank(&make("21克博物馆", "門尼", 258_000), &q),
            Some((1, 3_000))
        );
        assert_eq!(rank(&make("21克博物馆 (Live)", "門尼", 259_000), &q), None);
        assert_eq!(rank(&make("21克博物馆", "翻唱者", 259_000), &q), None);
        assert_eq!(rank(&make("21克博物馆", "門尼", 250_000), &q), None);
    }

    #[test]
    fn returns_only_synchronized_content() {
        let raw = |text: &str| RawLyric {
            raw_type: LyricsRawTypes::Lrc,
            text: text.into(),
        };
        assert!(line_lrc(&raw("[00:01.00]one\n[00:02.00]two"), Some(4_000)).is_some());
        assert!(line_lrc(&raw("just words"), None).is_none());
        assert!(line_lrc(&raw("[00:01.00]one\n[00:20.00]two"), Some(4_000)).is_none());
    }
}

#[cfg(test)]
mod live {
    use super::*;

    #[tokio::test]
    #[ignore = "performs live network requests to lyric providers"]
    async fn probe_providers() {
        for (title, artist, base, duration) in [
            (
                "21克博物馆 (Full of Empty)",
                "门尼",
                Some("21克博物馆"),
                Some(261_000),
            ),
            ("山丘", "李宗盛", None, None),
        ] {
            let query = Query {
                identities: vec![Identity {
                    title: title.into(),
                    artist: artist.into(),
                    translated_base: base.map(str::to_owned),
                }],
                duration_ms: duration,
            };
            let mut pending = JoinSet::new();
            for provider in [
                Searchers::QQMusic,
                Searchers::SodaMusic,
                Searchers::AmllTtmlDb,
            ] {
                let q = query.clone();
                pending.spawn(async move {
                    (
                        provider,
                        timeout(Duration::from_secs(7), from_provider(provider, &q))
                            .await
                            .ok()
                            .flatten(),
                    )
                });
            }
            while let Some(Ok((provider, hit))) = pending.join_next().await {
                // No lyrics, credentials, or URLs in the diagnostic output.
                eprintln!(
                    "{title}: {provider:?}: {}",
                    if hit.is_some() {
                        "validated synced lyrics"
                    } else {
                        "no validated hit"
                    }
                );
            }
        }
    }
}

#[cfg(test)]
mod ffi_tests {
    use super::*;
    use std::ffi::CStr;

    #[test]
    fn ffi_rejects_invalid_requests_and_missing_tokens() {
        let bad = b"{\"identities\":[]}";
        assert_eq!(unsafe { nr_lyrics_start(bad.as_ptr(), bad.len()) }, 0);
        assert_eq!(unsafe { nr_lyrics_start(std::ptr::null(), 1) }, 0);
        assert!(nr_lyrics_poll(0).is_null());
        nr_lyrics_cancel(0);
    }

    #[test]
    fn ffi_completed_result_is_taken_only_once() {
        let token = u64::MAX - 1;
        let handle = RUNTIME.as_ref().unwrap().spawn(async {});
        JOBS.lock().unwrap().insert(
            token,
            Job {
                result: Arc::new(Mutex::new(Some("{}".into()))),
                handle,
            },
        );
        let result = nr_lyrics_poll(token);
        assert!(!result.is_null());
        unsafe {
            assert_eq!(CStr::from_ptr(result).to_bytes(), b"{}");
            nr_lyrics_free(result);
        }
        assert!(nr_lyrics_poll(token).is_null());
    }
}
