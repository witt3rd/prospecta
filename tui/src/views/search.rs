//! Display the engine's single-question response in the order received.
use crate::{
    shell::{SearchHit, SearchReply},
    theme,
};
use ratatui::{
    layout::{Constraint, Layout, Rect},
    widgets::{Block, Paragraph, Row, Table, TableState, Wrap},
    Frame,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum SearchMode {
    #[default]
    Editing,
    Browsing,
}

#[derive(Default)]
pub struct SearchState {
    pub bank_id: Option<String>,
    pub query: String,
    pub mode: SearchMode,
    pub hits: Vec<SearchHit>,
    pub table: TableState,
    pub error: Option<String>,
    label: Option<String>,
}

impl SearchState {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn bind(&mut self, bank: Option<String>) {
        if self.bank_id != bank {
            *self = Self {
                bank_id: bank,
                ..Self::default()
            };
        }
    }

    pub(crate) fn clear_reply(&mut self) {
        self.hits.clear();
        self.error = None;
        self.label = None;
        self.table = TableState::default();
    }

    pub fn display(&mut self, reply: std::io::Result<SearchReply>) {
        self.clear_reply();
        match reply {
            Ok(reply) => {
                self.label = Some(reply.label());
                let [group] = reply.results;
                self.hits = group.results;
                if !self.hits.is_empty() {
                    self.table.select(Some(0));
                }
            }
            Err(e) => self.error = Some(e.to_string()),
        }
    }

    pub fn push_char(&mut self, c: char) {
        self.clear_reply();
        self.query.push(c);
    }

    pub fn backspace(&mut self) {
        self.clear_reply();
        self.query.pop();
    }

    pub fn select_next(&mut self) {
        if !self.hits.is_empty() {
            let next = self.table.selected().map_or(0, |i| i + 1);
            self.table.select(Some(next.min(self.hits.len() - 1)));
        }
    }

    pub fn select_prev(&mut self) {
        if !self.hits.is_empty() {
            self.table.select(Some(
                self.table.selected().unwrap_or_default().saturating_sub(1),
            ));
        }
    }
}

pub fn render(frame: &mut Frame, area: Rect, state: &mut SearchState) {
    let [input, results, preview] = Layout::vertical([
        Constraint::Length(3),
        Constraint::Min(4),
        Constraint::Length(8),
    ])
    .areas(area);
    let bank = state.bank_id.as_deref().unwrap_or("(no bank)");
    let cursor = if state.mode == SearchMode::Editing {
        "▏"
    } else {
        ""
    };
    frame.render_widget(
        Paragraph::new(format!("{}{cursor}", state.query))
            .block(Block::bordered().title(format!(" search · {bank} "))),
        input,
    );
    if let Some(error) = &state.error {
        frame.render_widget(
            Paragraph::new(error.as_str())
                .wrap(Wrap { trim: false })
                .style(theme::respect_no_color(theme::error()))
                .block(Block::bordered().title(" search failed ")),
            results,
        );
        return;
    }
    let Some(label) = state.label.as_deref() else {
        frame.render_widget(Paragraph::new("type a query and press Enter"), results);
        return;
    };
    let rows = state.hits.iter().map(|h| {
        Row::new([
            format!("{:.4}", h.relevance_score),
            h.match_kind.clone().unwrap_or_default(),
            h.source.clone(),
            h.content.lines().next().unwrap_or_default().to_owned(),
        ])
    });
    let widths = [
        Constraint::Length(9),
        Constraint::Length(16),
        Constraint::Percentage(30),
        Constraint::Min(10),
    ];
    let table = Table::new(rows, widths)
        .header(Row::new(["score", "match", "source", "passage"]))
        .row_highlight_style(theme::respect_no_color(theme::selected_row()))
        .block(Block::bordered().title(format!(" {label} · {} hits ", state.hits.len())));
    frame.render_stateful_widget(table, results, &mut state.table);
    if let Some(hit) = state.table.selected().and_then(|i| state.hits.get(i)) {
        frame.render_widget(
            Paragraph::new(hit.content.as_str())
                .wrap(Wrap { trim: false })
                .block(Block::bordered().title(format!(" preview · {} ", hit.source))),
            preview,
        );
    }
}
