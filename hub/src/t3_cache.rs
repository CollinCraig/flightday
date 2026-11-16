//! Two streaming passes: small index first, then one usage row at a time.
//! No full file buffer, JSON tree, or persisted copy of the usage cache.
use crate::{t3::CacheAccumulator, usage::Model};
use chrono::{DateTime, Utc};
use serde::{
    Deserialize,
    de::{self, DeserializeSeed, IgnoredAny, MapAccess, SeqAccess, Visitor},
};
use serde_json::Value;
use std::{
    collections::{BTreeMap, BTreeSet},
    fmt,
    fs::File,
    io::{BufReader, Read},
    path::Path,
};
#[derive(Deserialize, Default)]
struct ProviderIndex {
    #[serde(default)]
    p: String,
}
#[derive(Deserialize)]
struct Index {
    version: u64,
    #[serde(default)]
    models: Vec<Value>,
    #[serde(default)]
    strings: Vec<Value>,
    #[serde(default)]
    files: BTreeMap<String, ProviderIndex>,
    #[serde(default)]
    accounts: BTreeMap<String, ProviderIndex>,
}
const MAX_BYTES: u64 = 128 * 1024 * 1024;
pub(crate) fn read_models(
    path: &Path,
    cursor: bool,
    now: DateTime<Utc>,
) -> anyhow::Result<BTreeMap<String, Vec<Model>>> {
    let meta = std::fs::symlink_metadata(path)?;
    anyhow::ensure!(
        !meta.file_type().is_symlink() && meta.len() <= MAX_BYTES,
        "invalid cache file"
    );
    let index: Index =
        serde_json::from_reader(BufReader::new(File::open(path)?.take(MAX_BYTES + 1)))?;
    anyhow::ensure!(
        index.version == if cursor { 1 } else { 15 },
        "unknown cache version"
    );
    let mut acc = CacheAccumulator {
        records: BTreeMap::new(),
        providers: BTreeSet::new(),
        now,
    };
    let mut occurrences = BTreeMap::new();
    let mut parser = serde_json::Deserializer::from_reader(BufReader::new(
        File::open(path)?.take(MAX_BYTES + 1),
    ));
    Seed {
        mode: 0,
        index: &index,
        cursor,
        acc: &mut acc,
        provider: "",
        occurrences: &mut occurrences,
    }
    .deserialize(&mut parser)?;
    parser.end()?;
    let after = std::fs::metadata(path)?;
    anyhow::ensure!(
        meta.len() == after.len() && meta.modified()? == after.modified()?,
        "cache changed during read"
    );
    acc.finish()
}
struct Seed<'a> {
    mode: u8,
    index: &'a Index,
    cursor: bool,
    acc: &'a mut CacheAccumulator,
    provider: &'a str,
    occurrences: &'a mut BTreeMap<String, u64>,
}
impl<'de> DeserializeSeed<'de> for Seed<'_> {
    type Value = ();
    fn deserialize<D: de::Deserializer<'de>>(self, d: D) -> Result<(), D::Error> {
        if self.mode == 3 {
            d.deserialize_seq(self)
        } else {
            d.deserialize_map(self)
        }
    }
}
impl<'de> Visitor<'de> for Seed<'_> {
    type Value = ();
    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "T3 cache map or record array")
    }
    fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
        let mut found = 0;
        while let Some(key) = map.next_key::<String>()? {
            match self.mode {
                0 if key == if self.cursor { "accounts" } else { "files" } => {
                    found += 1;
                    map.next_value_seed(Seed {
                        mode: 1,
                        index: self.index,
                        cursor: self.cursor,
                        acc: self.acc,
                        provider: "",
                        occurrences: self.occurrences,
                    })?;
                }
                1 => {
                    let entries = if self.cursor {
                        &self.index.accounts
                    } else {
                        &self.index.files
                    };
                    let p = if self.cursor {
                        "cursor"
                    } else {
                        entries.get(&key).map(|x| x.p.as_str()).unwrap_or("")
                    };
                    if [
                        "claude",
                        "codex",
                        "grok",
                        "pi",
                        "cursor",
                        "gemini",
                        "antigravity",
                    ]
                    .contains(&p)
                    {
                        self.acc.providers.insert(p.into());
                        self.occurrences.clear();
                        map.next_value_seed(Seed {
                            mode: 2,
                            index: self.index,
                            cursor: self.cursor,
                            acc: self.acc,
                            provider: p,
                            occurrences: self.occurrences,
                        })?;
                    } else {
                        map.next_value::<IgnoredAny>()?;
                    }
                }
                2 if (self.cursor && key == "records")
                    || (!self.cursor && (key == "r" || key == "t")) =>
                {
                    found += 1;
                    map.next_value_seed(Seed {
                        mode: 3,
                        index: self.index,
                        cursor: self.cursor,
                        acc: self.acc,
                        provider: self.provider,
                        occurrences: self.occurrences,
                    })?;
                }
                _ => {
                    map.next_value::<IgnoredAny>()?;
                }
            }
        }
        if (self.mode == 0 && found != 1)
            || (self.mode == 2 && found != if self.cursor { 1 } else { 2 })
        {
            return Err(de::Error::custom("missing cache rows"));
        }
        Ok(())
    }
    fn visit_seq<S: SeqAccess<'de>>(self, mut seq: S) -> Result<(), S::Error> {
        while let Some(row) = seq.next_element::<Value>()? {
            let names = if self.cursor {
                &self.index.strings
            } else {
                &self.index.models
            };
            self.acc
                .row(&row, self.provider, names, self.cursor, self.occurrences)
                .map_err(de::Error::custom)?;
        }
        Ok(())
    }
}
