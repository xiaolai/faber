//! Restricted single-document YAML. Coordinates use Unicode scalars. Consumers
//! can translate the offending line to native grapheme offsets when displaying it.
use std::collections::BTreeMap;
#[derive(Clone, Debug, PartialEq)]
pub enum Value {
    Null,
    Bool(bool),
    Integer(i64),
    Number(f64),
    String(String),
    Array(Vec<Value>),
    Object(BTreeMap<String, Value>),
}
#[derive(Debug)]
pub struct Error {
    pub line: usize,
    pub column: usize,
    pub message: String,
}
type Result<T> = std::result::Result<T, Error>;
struct Reader {
    lines: Vec<Vec<char>>,
    row: usize,
    col: usize,
}
pub fn parse(input: &str) -> Result<Value> {
    let mut lines = vec![Vec::new()];
    let mut chars = input.trim_start_matches('\u{feff}').chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\n' | '\r' | '\u{b}' | '\u{c}' | '\u{85}' | '\u{2028}' | '\u{2029}' => {
                if c == '\r' && chars.peek() == Some(&'\n') {
                    chars.next();
                }
                lines.push(Vec::new())
            }
            c if c < ' ' => {
                return Err(Error {
                    line: lines.len(),
                    column: lines.last().unwrap().len() + 1,
                    message: "Tabs and control characters are not allowed".into(),
                })
            }
            _ => lines.last_mut().unwrap().push(c),
        }
    }
    let mut r = Reader {
        lines,
        row: 0,
        col: 0,
    };
    r.skip();
    if r.marker("---") {
        r.col += 3;
        r.skip()
    }
    if r.eof() {
        return Ok(Value::Null);
    }
    let value = r.block(0)?;
    if r.marker("...") {
        r.col += 3;
        r.finish()?
    }
    if !r.eof() {
        return Err(r.error("Unexpected indentation or additional document"));
    }
    Ok(value)
}
impl Reader {
    fn line(&self) -> &[char] {
        self.lines.get(self.row).map_or(&[], Vec::as_slice)
    }
    fn eof(&self) -> bool {
        self.row == self.lines.len()
    }
    fn cur(&self) -> Option<char> {
        self.line().get(self.col).copied()
    }
    fn end(&self) -> bool {
        matches!(self.cur(), None | Some('#'))
    }
    fn sep(&self, i: usize) -> bool {
        matches!(self.line().get(i + 1), None | Some(' '))
    }
    fn item(&self) -> bool {
        self.cur() == Some('-') && self.sep(self.col)
    }
    fn marker(&self, s: &str) -> bool {
        self.col == 0 && self.line().iter().copied().take(3).eq(s.chars()) && self.sep(2)
    }
    fn at(&self, i: usize, msg: &str) -> Error {
        let (line, column) = if self.eof() {
            (self.row, self.lines.last().unwrap().len() + 1)
        } else {
            (self.row + 1, i + 1)
        };
        Error {
            line,
            column,
            message: msg.into(),
        }
    }
    fn error(&self, msg: &str) -> Error {
        self.at(self.col, msg)
    }
    fn spaces(&mut self) {
        while self.cur() == Some(' ') {
            self.col += 1
        }
    }
    fn skip(&mut self) {
        while !self.eof() {
            self.spaces();
            if !self.end() {
                break;
            }
            self.row += 1;
            self.col = 0
        }
    }
    fn gap(&self) -> Result<()> {
        if self.cur() == Some('#') {
            return Err(self.error("A comment requires a separating space"));
        }
        Ok(())
    }
    fn finish(&mut self) -> Result<()> {
        self.gap()?;
        self.spaces();
        if !self.end() {
            return Err(self.error("Unexpected content after value"));
        }
        self.row += 1;
        self.col = 0;
        self.skip();
        Ok(())
    }
    fn flow_space(&mut self) -> Result<()> {
        self.gap()?;
        self.skip();
        if self.eof() {
            return Err(self.error("Unterminated flow collection"));
        }
        Ok(())
    }
    fn mapping(&mut self) -> Result<bool> {
        match self.cur() {
            Some('{' | '[') => Ok(false),
            Some('"' | '\'') => {
                let start = self.col;
                self.quoted()?;
                self.spaces();
                let map = self.cur() == Some(':') && self.sep(self.col);
                self.col = start;
                Ok(map)
            }
            _ => {
                for i in self.col..self.line().len() {
                    let c = self.line()[i];
                    if c == '#' && (i == self.col || self.line()[i - 1] == ' ') {
                        break;
                    }
                    if c == ':' && self.sep(i) {
                        return Ok(true);
                    }
                }
                Ok(false)
            }
        }
    }
    fn block(&mut self, d: u8) -> Result<Value> {
        if d >= 64 {
            return Err(self.error("Nesting limit exceeded"));
        }
        let indent = self.col;
        if self.item() {
            let mut a = Vec::new();
            while self.col == indent && self.item() {
                self.col += 1;
                self.spaces();
                self.skip();
                a.push(if self.col > indent {
                    self.block(d + 1)?
                } else {
                    Value::Null
                });
            }
            return Ok(Value::Array(a));
        }
        if self.mapping()? {
            let mut obj = BTreeMap::new();
            while !self.eof()
                && self.col == indent
                && !self.item()
                && !self.marker("...")
                && !self.marker("---")
            {
                let k = self.key(&obj, false)?;
                self.spaces();
                let v = if self.end() {
                    self.skip();
                    if self.col > indent || (self.col == indent && self.item()) {
                        self.block(d + 1)?
                    } else {
                        Value::Null
                    }
                } else {
                    let v = self.inline(false, d + 1)?;
                    self.finish()?;
                    v
                };
                obj.insert(k, v);
            }
            return Ok(Value::Object(obj));
        }
        let value = self.inline(false, d)?;
        self.finish()?;
        Ok(value)
    }
    fn check(&self) -> Result<()> {
        match self.cur() {
            Some(c) if "-?:".contains(c) && self.sep(self.col) => {
                Err(self.error("Unexpected YAML indicator"))
            }
            Some(c) if !",[]{}&*!|>%@\u{60}#".contains(c) => Ok(()),
            _ => Err(self
                .error("Expected a value without anchors, aliases, tags or reserved indicators")),
        }
    }
    fn key(&mut self, map: &BTreeMap<String, Value>, flow: bool) -> Result<String> {
        let start = self.col;
        let k = if matches!(self.cur(), Some('"' | '\'')) {
            let k = self.quoted()?;
            self.spaces();
            k
        } else {
            self.check()?;
            while let Some(c) = self.cur() {
                if c == ':'
                    && (self.sep(self.col) || (flow && ",{}[]".contains(self.line()[self.col + 1])))
                {
                    break;
                }
                if (flow && ",[]{}".contains(c))
                    || (c == '#' && (self.col == start || self.line()[self.col - 1] == ' '))
                {
                    return Err(self.error("Expected ':' after key"));
                }
                self.col += 1;
            }
            self.line()[start..self.col]
                .iter()
                .collect::<String>()
                .trim()
                .to_owned()
        };
        if k.is_empty() || self.cur() != Some(':') || (!flow && !self.sep(self.col)) {
            return Err(self.at(start, "Expected a mapping key followed by ':'"));
        }
        if k == "<<" {
            return Err(self.at(start, "Merge keys are not supported"));
        }
        if map.contains_key(&k) {
            return Err(self.at(start, &format!("Duplicate key '{k}'")));
        }
        self.col += 1;
        Ok(k)
    }
    fn inline(&mut self, flow: bool, d: u8) -> Result<Value> {
        if d >= 64 {
            return Err(self.error("Nesting limit exceeded"));
        }
        match self.cur() {
            Some('"' | '\'') => Ok(Value::String(self.quoted()?)),
            Some('{' | '[') => {
                let object = self.cur() == Some('{');
                let end = if object { '}' } else { ']' };
                let mut map = BTreeMap::new();
                let mut arr = Vec::new();
                self.col += 1;
                self.flow_space()?;
                while self.cur() != Some(end) {
                    if object {
                        let key = self.key(&map, true)?;
                        self.flow_space()?;
                        let v = if self.cur() == Some(',') || self.cur() == Some(end) {
                            Value::Null
                        } else {
                            self.inline(true, d + 1)?
                        };
                        map.insert(key, v);
                    } else {
                        arr.push(self.inline(true, d + 1)?)
                    }
                    self.flow_space()?;
                    if self.cur() == Some(end) {
                        break;
                    }
                    if self.cur() != Some(',') {
                        return Err(self.error(&format!("Expected ',' or '{end}'")));
                    }
                    self.col += 1;
                    self.flow_space()?;
                }
                self.col += 1;
                Ok(if object {
                    Value::Object(map)
                } else {
                    Value::Array(arr)
                })
            }
            _ => self.plain(flow),
        }
    }
    fn plain(&mut self, flow: bool) -> Result<Value> {
        self.check()?;
        let start = self.col;
        while let Some(c) = self.cur() {
            if (flow && ",[]{}".contains(c))
                || (c == '#' && (self.col == start || self.line()[self.col - 1] == ' '))
            {
                break;
            }
            if c == ':' && self.sep(self.col) {
                return Err(self.error("Unexpected ':' in plain scalar"));
            }
            self.col += 1;
        }
        while self.col > start && self.line()[self.col - 1] == ' ' {
            self.col -= 1
        }
        let s: String = self.line()[start..self.col].iter().collect();
        match s.as_str() {
            "null" | "Null" | "NULL" | "~" => return Ok(Value::Null),
            "true" | "True" | "TRUE" => return Ok(Value::Bool(true)),
            "false" | "False" | "FALSE" => return Ok(Value::Bool(false)),
            _ => (),
        }
        let (base, digits) = if let Some(t) = s.strip_prefix("0x") {
            (16, t)
        } else if let Some(t) = s.strip_prefix("0o") {
            (8, t)
        } else {
            (10, s.as_str())
        };
        let unsigned = if base == 10 {
            digits.strip_prefix(['+', '-']).unwrap_or(digits)
        } else {
            digits
        };
        if !unsigned.is_empty() && unsigned.chars().all(|c| c.is_digit(base)) {
            return i64::from_str_radix(digits, base)
                .map(Value::Integer)
                .map_err(|_| self.at(start, "Integer exceeds Int64 range"));
        }
        if matches!(
            s.to_ascii_lowercase().as_str(),
            ".nan" | ".inf" | "+.inf" | "-.inf"
        ) {
            return Err(self.at(start, "Non-finite numbers are not supported"));
        }
        if s.bytes().all(|c| b"+-0123456789.eE".contains(&c)) {
            if let Ok(n) = s.parse::<f64>() {
                if !n.is_finite() {
                    return Err(self.at(start, "Invalid number"));
                }
                return Ok(Value::Number(n));
            }
        }
        Ok(Value::String(s))
    }
    fn quoted(&mut self) -> Result<String> {
        let start = self.col;
        let q = self.line()[start];
        self.col += 1;
        let mut out = String::new();
        while let Some(c) = self.cur() {
            self.col += 1;
            if c == q {
                if q != '\'' || self.cur() != Some(q) {
                    return Ok(out);
                }
                self.col += 1
            }
            out.push(if c == '\\' && q == '"' {
                self.escape()?
            } else {
                c
            })
        }
        Err(self.at(start, "Unterminated quoted string"))
    }
    fn escape(&mut self) -> Result<char> {
        let c = self
            .cur()
            .ok_or_else(|| self.error("Missing escape character"))?;
        self.col += 1;
        Ok(match c {
            '0' => '\0',
            'a' => '\x07',
            'b' => '\x08',
            't' => '\t',
            'n' => '\n',
            'v' => '\x0b',
            'f' => '\x0c',
            'r' => '\r',
            'e' => '\x1b',
            'N' => '\u{85}',
            '_' => '\u{a0}',
            'L' => '\u{2028}',
            'P' => '\u{2029}',
            ' ' | '"' | '/' | '\\' => c,
            'x' | 'u' | 'U' => {
                let end = self.col
                    + match c {
                        'x' => 2,
                        'u' => 4,
                        _ => 8,
                    };
                let scalar = self
                    .line()
                    .get(self.col..end)
                    .and_then(|s| u32::from_str_radix(&s.iter().collect::<String>(), 16).ok())
                    .and_then(char::from_u32)
                    .ok_or_else(|| self.error("Invalid Unicode escape"))?;
                self.col = end;
                scalar
            }
            _ => return Err(self.at(self.col - 2, "Unknown escape")),
        })
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounds() {
        for n in 0..=70 {
            let input = format!("{}0{}", "[".repeat(n), "]".repeat(n));
            assert_eq!(parse(&input).is_ok(), n < 64)
        }
        for bad in [
            "x: 1\nx: 2",
            "{a: [a",
            "---\na: &b foo",
            "x: 1e999",
            "x: 9223372036854775808",
            "\"\\uD800\"",
        ] {
            assert!(parse(bad).is_err(), "{bad}")
        }
    }
    #[test]
    fn scalar_types() {
        assert_eq!(
            parse("[0x10, 0o20, 16.0, 01, 'a''b', \"\\0\"]").unwrap(),
            Value::Array(vec![
                Value::Integer(16),
                Value::Integer(16),
                Value::Number(16.),
                Value::Integer(1),
                Value::String("a'b".into()),
                Value::String("\0".into())
            ])
        )
    }
}
