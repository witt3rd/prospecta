//! Terminal navigation only. Never infer a target bank from a failed request.
use crate::{
    shell::{self, Bank},
    theme,
    views::{
        retain::{self, RetainField, RetainState, RetainStatus},
        search::{self, SearchMode, SearchState},
    },
};
use crossterm::event::{self, Event, KeyCode::*, KeyEventKind, KeyModifiers};
use ratatui::{
    layout::{Constraint, Layout},
    widgets::{Block, List, ListState, Paragraph, Wrap},
    DefaultTerminal,
};

pub async fn run(terminal: &mut DefaultTerminal, mut banks: Vec<Bank>) -> std::io::Result<()> {
    let mut selection = ListState::default().with_selected(Some(0));
    let mut search = SearchState::new();
    let mut form = None::<RetainState>;
    let mut report = None::<String>;
    let mut scroll = 0u16;
    loop {
        let bank = selection.selected().and_then(|i| banks.get(i));
        terminal.draw(|f| {
            let [area, footer] =
                Layout::vertical([Constraint::Min(1), Constraint::Length(1)]).areas(f.area());
            let hint = if let Some(text) = &report {
                f.render_widget(
                    Paragraph::new(text.as_str())
                        .wrap(Wrap { trim: false })
                        .scroll((scroll, 0)),
                    area,
                );
                "↑↓ scroll · Esc back"
            } else if search.bank_id.is_some() {
                search::render(f, area, &mut search);
                match search.mode {
                    SearchMode::Editing => {
                        "Enter search · Esc browse · Ctrl-R retain · Ctrl-C quit"
                    }
                    SearchMode::Browsing => {
                        "↑↓ select · Enter edit · R retain · Esc banks · q quit"
                    }
                }
            } else {
                let rows = banks.iter().map(|b| {
                    format!(
                        "{} · {} · dim={} · {}",
                        b.bank_id,
                        b.profile,
                        b.embedding_dim,
                        b.mission.as_deref().unwrap_or_default()
                    )
                });
                let list = List::new(rows)
                    .highlight_style(theme::respect_no_color(theme::selected_row()))
                    .highlight_symbol("› ")
                    .block(Block::bordered().title(format!(" {} banks ", banks.len())));
                f.render_stateful_widget(list, area, &mut selection);
                "↑↓ select · Enter search · R retain · a accounting · r refresh · q quit"
            };
            f.render_widget(Paragraph::new(hint), footer);
            if let Some(state) = &form {
                retain::render(f, f.area(), state);
            }
        })?;
        let Event::Key(key) = event::read()? else {
            continue;
        };
        if key.kind != KeyEventKind::Press {
            continue;
        }
        let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
        if ctrl && key.code == Char('c') {
            break;
        }
        if let Some(state) = &mut form {
            match key.code {
                Esc => form = None,
                Char('s') if ctrl && state.can_submit() => {
                    if let Some(id) = &state.bank_id {
                        state.status =
                            match shell::retain(id, &state.content, &state.source, &state.tags)
                                .await
                            {
                                Ok(id) => RetainStatus::Ok(id.to_string()),
                                Err(e) => RetainStatus::Failed(e.to_string()),
                            };
                        search.clear_reply();
                    }
                }
                Enter if state.field == RetainField::Content => state.push_char('\n'),
                Tab | Down | Enter => state.field = state.field.next(),
                BackTab | Up => state.field = state.field.prev(),
                Backspace => state.backspace(),
                Char(c) if !ctrl => state.push_char(c),
                _ => (),
            }
            continue;
        }
        if report.is_some() {
            match key.code {
                Esc | Char('q') => report = None,
                Up => scroll = scroll.saturating_sub(1),
                Down => scroll = scroll.saturating_add(1),
                _ => (),
            }
            continue;
        }
        let editing = search.bank_id.is_some() && search.mode == SearchMode::Editing;
        if (ctrl && key.code == Char('r')) || (!editing && key.code == Char('R')) {
            if let Some(b) = bank {
                let mut state = RetainState::new();
                state.bank_id = Some(b.bank_id.clone());
                form = Some(state);
            }
        } else if let Some(id) = &search.bank_id {
            match key.code {
                Enter if editing => {
                    let reply = shell::search(id, &search.query).await;
                    search.display(reply);
                    search.mode = SearchMode::Browsing;
                }
                Esc if editing => search.mode = SearchMode::Browsing,
                Backspace if editing => search.backspace(),
                Char(c) if editing && !ctrl => search.push_char(c),
                Esc => search.bind(None),
                Enter => search.mode = SearchMode::Editing,
                Char('q') => break,
                Up => search.select_prev(),
                Down => search.select_next(),
                _ => (),
            }
        } else {
            match key.code {
                Char('q') | Esc => break,
                Up => selection.select_previous(),
                Down => selection.select_next(),
                Enter => search.bind(bank.map(|b| b.bank_id.clone())),
                Char('a') => {
                    if let Some(b) = bank {
                        scroll = 0;
                        report = Some(
                            shell::accounting(&b.bank_id)
                                .await
                                .unwrap_or_else(|e| e.to_string()),
                        );
                    }
                }
                Char('r') => {
                    selection.select(Some(0));
                    banks = shell::banks().await?;
                }
                _ => (),
            }
        }
    }
    Ok(())
}
