use prospecta_tui::views::search::{self, SearchState};
use ratatui::{backend::TestBackend, Terminal};

fn render(state: &mut SearchState) -> String {
    let mut terminal = Terminal::new(TestBackend::new(160, 32)).unwrap();
    terminal
        .draw(|f| search::render(f, f.area(), state))
        .unwrap();
    terminal
        .backend()
        .buffer()
        .content
        .iter()
        .map(|c| c.symbol())
        .collect()
}

fn populated() -> SearchState {
    let mut state = SearchState::new();
    state.bind(Some("trial".into()));
    state.display(Ok(serde_json::from_str(r#"{
        "outcome":"partial", "degraded":true,"reason":"reranker_unavailable",
        "results":[{"results":[
          {"source":"first","content":"amber\nqualification","relevance_score":0.1,"match_kind":"semantic"},
          {"source":"second","content":"indigo","relevance_score":0.9}]}]}"#).unwrap()));
    state
}

#[test]
fn preserves_engine_order_status_and_preview() {
    let mut state = populated();
    let s = render(&mut state);
    assert!(s.contains("partial · degraded: reranker_unavailable"));
    assert!(s.find("amber").unwrap() < s.find("indigo").unwrap());
    assert!(s.contains("semantic") && s.contains("qualification"));
    state.select_prev();
    assert_eq!(state.table.selected(), Some(0));
    state.select_next();
    state.select_next();
    assert!(render(&mut state).contains("preview · second"));
}

#[test]
fn stale_evidence_clears_on_error_edit_and_bank_change() {
    let mut state = populated();
    state.display(Err(std::io::Error::other("denied")));
    let s = render(&mut state);
    assert!(s.contains("denied") && !s.contains("amber"));
    let mut state = populated();
    state.push_char('x');
    assert!(state.hits.is_empty() && render(&mut state).contains("x▏"));
    let mut state = populated();
    state.bind(Some("other".into()));
    assert!(state.hits.is_empty() && render(&mut state).contains("search · other"));
}

#[test]
fn incomplete_is_not_a_clean_miss() {
    let mut state = populated();
    state.display(Ok(serde_json::from_str(
        r#"{"outcome":"incomplete","degraded":true,"results":[{"results":[]}]}"#,
    )
    .unwrap()));
    assert!(render(&mut state).contains("incomplete · degraded"));
    assert!(state.hits.is_empty());
}
