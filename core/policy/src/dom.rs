//! A browser evaluates the same projection table locally for each measured node.
//! No raw form values or editable text need to cross the driver boundary.
use std::{
    ffi::{c_char, CString},
    sync::OnceLock,
};

pub fn sample(
    view: bool,
    visible: bool,
    editable: bool,
    nested: bool,
    link: bool,
    safe: bool,
) -> u8 {
    if !view || !visible {
        0
    } else if editable {
        1
    } else if link && safe {
        if nested {
            3
        } else {
            4
        }
    } else if nested {
        1
    } else {
        2
    }
}

#[no_mangle]
pub extern "C" fn faber_dom_plan_v1() -> *const c_char {
    static PLAN: OnceLock<CString> = OnceLock::new();
    PLAN.get_or_init(||{
        let table:Vec<_>=(0u8..64).map(|bits|{
            let [v,s,e,n,l,h]=[1,2,4,8,16,32].map(|mask| bits & mask !=0);
            sample(v,s,e,n,l,h)
        }).collect();
        CString::new(format!(r#"{{
            "nodes":"a[href],button,input,select,textarea,label,[role],[id],[data-testid],img,video,h1,h2,h3,p,li,summary,article,nav,main,section,header,footer,div,span",
            "props":["fontSize","lineHeight","display","color","backgroundColor","overflow","whiteSpace","visibility","position"],
            "private":"input,textarea,select,[contenteditable]",
            "label":"a,button,label,h1,h2,h3,p",
            "link":"a[href]:not([download])",
            "scan":5000,"limit":150,"depth":8,"id":96,"key":256,"text":100,"style":80,"href":2048,
            "projection":{table:?}
        }}"#)).expect("static DOM policy")
    }).as_ptr()
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn private_nodes_never_export_text_or_links() {
        for bits in 0..64 {
            let [v, s, e, n, l, h] = [1, 2, 4, 8, 16, 32].map(|mask| bits & mask != 0);
            let action = sample(v, s, e, n, l, h);
            assert_eq!(action != 0, v && s);
            assert_eq!(matches!(action, 2 | 4), v && s && !e && !n);
            assert_eq!(action >= 3, v && s && !e && l && h);
        }
    }
}
