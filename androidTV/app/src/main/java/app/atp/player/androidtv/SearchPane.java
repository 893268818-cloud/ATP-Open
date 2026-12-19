package app.atp.player.androidtv;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.KeyEvent;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.GridView;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static app.atp.player.androidtv.TvUi.*;

/** 支持遥控器多行拼音键盘、系统输入法、首字母联想和常用搜索。 */
final class SearchPane {
    final LinearLayout view;
    private static final int CHARACTERS_PER_PAGE = 7;
    private final MainActivity activity;
    private final TvUi ui;
    private final Catalog catalog;
    private final SearchIndex index;
    private final SearchIndex.Shortcut[] favorites = SearchIndex.FAVORITES;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final EditText input;
    private final TextView compose;
    private final TextView status;
    private final List<Button> characterButtons = new ArrayList<>();
    private final List<Button> suggestionButtons = new ArrayList<>();
    private final PosterGrid cards;
    private final GridView grid;
    private final StringBuilder pending = new StringBuilder();
    private List<String> characters = new ArrayList<>();
    private List<String> suggestions = new ArrayList<>();
    private int characterPage;
    private int revision;
    private boolean editingInternally;
    private Button candidateNext;
    private Button submit;

    SearchPane(MainActivity activity, TvUi ui, Catalog catalog, SearchIndex index, PosterGrid.Images images) {
        this.activity = activity;
        this.ui = ui;
        this.catalog = catalog;
        this.index = index;
        view = ui.column();
        ui.label(view, "搜索");
        LinearLayout bar = ui.row();
        input = new EditText(activity);
        input.setTextSize(17);
        input.setTextColor(INK);
        input.setHintTextColor(MUTED);
        input.setHint("输入片名、拼音或首字母");
        input.setSingleLine(true);
        input.setImeOptions(EditorInfo.IME_ACTION_SEARCH | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        input.setPadding(ui.dp(10), ui.dp(3), ui.dp(10), ui.dp(3));
        input.setMinHeight(ui.dp(40));
        android.graphics.drawable.StateListDrawable states = new android.graphics.drawable.StateListDrawable();
        states.addState(new int[]{android.R.attr.state_focused}, ui.outline(PANEL, GOLD, 2, 7));
        states.addState(new int[]{}, ui.fill(PANEL, 7));
        input.setBackground(states);
        ui.cell(bar, input, 5);
        submit = ui.button("搜索", () -> search(query()));
        ui.cell(bar, submit, 1);
        ui.cell(bar, ui.button("清空", () -> {
            pending.setLength(0);
            input.setText("");
            cardsClear();
        }), 1);
        view.addView(bar);
        ui.gap(view, 9);

        LinearLayout split = ui.row();
        view.addView(split, new LinearLayout.LayoutParams(MATCH, 0, 1));
        LinearLayout keyboard = ui.column();
        keyboard.setPadding(0, 0, ui.dp(12), 0);
        split.addView(keyboard, new LinearLayout.LayoutParams(0, MATCH, 0.94f));
        compose = ui.text("拼音键盘", 14, GOLD, true);
        compose.setSingleLine();
        keyboard.addView(compose);
        ui.gap(keyboard, 4);
        for (String row : new String[]{"QWERTYUIO", "PASDFGHJK", "LZXCVBNM"}) {
            LinearLayout letters = ui.row();
            row.chars().forEach(ch -> {
                String key = Character.toString((char) ch);
                Button button = key(key, () -> {
                    if (pending.length() < 32) {
                        pending.append(Character.toLowerCase((char) ch));
                        refresh(true);
                    }
                });
                ui.cell(letters, button, 1);
            });
            if (letters.getChildCount() < 9) {
                ui.cell(letters, key("⌫", this::delete), 1);
            }
            keyboard.addView(letters);
            ui.gap(keyboard, 4);
        }
        LinearLayout candidateRow = ui.row();
        for (int i = 0; i < CHARACTERS_PER_PAGE; i++) {
            int slot = i;
            Button candidate = key("", () -> chooseCharacter(slot));
            characterButtons.add(candidate);
            ui.cell(candidateRow, candidate, 1);
        }
        candidateNext = key("›", () -> {
            characterPage = (characterPage + 1) * CHARACTERS_PER_PAGE < characters.size() ? characterPage + 1 : 0;
            showCharacters();
        });
        candidateNext.setContentDescription("下一组候选字");
        ui.cell(candidateRow, candidateNext, 1);
        keyboard.addView(candidateRow);
        ui.gap(keyboard, 7);
        ui.label(keyboard, "片名联想");
        for (int rowIndex = 0; rowIndex < 2; rowIndex++) {
            LinearLayout row = ui.row();
            for (int i = 0; i < 2; i++) {
                int slot = suggestionButtons.size();
                Button pick = ui.button("", () -> {
                    if (slot < suggestions.size()) {
                        select(suggestions.get(slot));
                    }
                });
                pick.setSingleLine(true);
                pick.setEllipsize(android.text.TextUtils.TruncateAt.END);
                suggestionButtons.add(pick);
                ui.cell(row, pick, 1);
            }
            keyboard.addView(row);
            ui.gap(keyboard, 4);
        }

        LinearLayout results = ui.column();
        split.addView(results, new LinearLayout.LayoutParams(0, MATCH, 1.33f));
        LinearLayout quick = ui.row();
        for (SearchIndex.Shortcut item : favorites) {
            ui.cell(quick, ui.button(item.label(), () -> select(item.label())), 1);
        }
        results.addView(quick);
        ui.gap(results, 3);
        status = ui.text("可用上方常用搜索直接找片", 12, MUTED, false);
        status.setMaxLines(1);
        results.addView(status, new LinearLayout.LayoutParams(MATCH, ui.dp(23)));
        cards = new PosterGrid(activity, ui, images);
        grid = cards.view(4);
        grid.setOnItemClickListener((parent, item, position, id) -> activity.openDetail(cards.getItem(position), null));
        results.addView(grid, new LinearLayout.LayoutParams(MATCH, 0, 1));

        input.setOnEditorActionListener((field, action, event) -> {
            if (action == EditorInfo.IME_ACTION_SEARCH
                    || (event != null && event.getKeyCode() == KeyEvent.KEYCODE_ENTER && event.getAction() == KeyEvent.ACTION_DOWN)) {
                search(query());
                return true;
            }
            return false;
        });
        input.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
            @Override public void afterTextChanged(Editable value) {
                if (!editingInternally) {
                    pending.setLength(0);
                    refresh(true);
                }
            }
        });
        refresh(true);
    }

    private Button key(String label, Runnable click) {
        Button button = ui.button(label, click);
        button.setPadding(0, ui.dp(4), 0, ui.dp(4));
        return button;
    }

    private String query() {
        return (input.getText().toString() + pending).trim();
    }

    private void cardsClear() {
        cards.clear();
        status.setText("可用上方常用搜索直接找片");
    }

    void indexReady() {
        refresh(false);
    }

    private void refresh(boolean newInput) {
        if (newInput) {
            revision++;
            characterPage = 0;
        }
        String value = pending.toString();
        compose.setText(value.isEmpty() ? "拼音键盘" : "拼音  " + value);
        characters = index.characters(value);
        showCharacters();

        String text = input.getText().toString().trim();
        String typed = query();
        suggestions = index.suggestions(typed);
        if (!text.isEmpty() && !characters.isEmpty()) {
            for (int i = 0; i < Math.min(4, characters.size()) && suggestions.size() < 5; i++) {
                for (String pick : index.suggestions(text + characters.get(i))) {
                    if (!suggestions.contains(pick)) {
                        suggestions.add(pick);
                    }
                }
            }
        }
        for (int i = 0; i < suggestionButtons.size(); i++) {
            boolean available = i < suggestions.size();
            Button button = suggestionButtons.get(i);
            button.setText(available ? suggestions.get(i) : "");
            button.setVisibility(available ? View.VISIBLE : View.INVISIBLE);
        }
        handler.removeCallbacksAndMessages(null);
        if (newInput && value.isEmpty() && text.codePointCount(0, text.length()) >= 2 && !text.matches("[a-zA-Z0-9 ]+")) {
            int expected = revision;
            handler.postDelayed(() -> activity.load(() -> {
                SearchIndex.Shortcut item = index.shortcut(text);
                List<Catalog.Title> titles = catalog.search(item == null ? text : item.query(), "");
                index.remember(titles);
                return titles;
            }, (result, error) -> {
                if (revision == expected && view.isAttachedToWindow() && result != null) {
                    refresh(false);
                }
            }), 650);
        }
    }

    private void showCharacters() {
        for (int i = 0; i < characterButtons.size(); i++) {
            int offset = characterPage * CHARACTERS_PER_PAGE + i;
            Button button = characterButtons.get(i);
            boolean available = offset < characters.size();
            button.setText(available ? characters.get(offset) : "");
            button.setVisibility(available ? View.VISIBLE : View.INVISIBLE);
        }
        candidateNext.setVisibility(characters.size() > CHARACTERS_PER_PAGE ? View.VISIBLE : View.INVISIBLE);
    }

    private void chooseCharacter(int slot) {
        int offset = characterPage * CHARACTERS_PER_PAGE + slot;
        if (offset < characters.size()) {
            editingInternally = true;
            input.append(characters.get(offset));
            editingInternally = false;
            pending.setLength(0);
            refresh(true);
            submit.requestFocus();
        }
    }

    private void delete() {
        if (pending.length() > 0) {
            pending.deleteCharAt(pending.length() - 1);
        } else if (input.length() > 0) {
            Editable value = input.getText();
            editingInternally = true;
            int from = Character.offsetByCodePoints(value, value.length(), -1);
            value.delete(from, value.length());
            editingInternally = false;
        }
        refresh(true);
    }

    private void select(String text) {
        pending.setLength(0);
        editingInternally = true;
        input.setText(text);
        editingInternally = false;
        refresh(false);
        search(text);
    }

    private void search(String draft) {
        if (draft.isEmpty()) {
            input.requestFocus();
            return;
        }
        int expected = ++revision;
        handler.removeCallbacksAndMessages(null);
        InputMethodManager keyboard = (InputMethodManager) activity.getSystemService(Context.INPUT_METHOD_SERVICE);
        keyboard.hideSoftInputFromWindow(input.getWindowToken(), 0);
        List<Catalog.Title> local = index.matches(draft);
        cards.clear();
        cards.append(local);
        status.setText("正在搜索 " + draft + "…");
        SearchIndex.Shortcut shortcut = index.shortcut(draft);
        boolean roman = draft.matches("[A-Za-z0-9 ]+");
        String keyword = shortcut != null ? shortcut.query() : roman && !local.isEmpty() ? local.get(0).name() : draft;
        String fallback = shortcut != null ? shortcut.fallback() : "";
        activity.load(() -> {
            List<Catalog.Title> titles = catalog.search(keyword, fallback);
            index.remember(titles);
            return titles;
        }, (found, error) -> {
            if (expected != revision) {
                return;
            }
            Map<Long, Catalog.Title> all = new LinkedHashMap<>();
            if (found != null) {
                for (Catalog.Title title : found) {
                    if (shortcut == null || title.name().contains(shortcut.fallback())
                            || title.name().contains(shortcut.label()) || title.name().contains(shortcut.query())) {
                        all.put(title.id(), title);
                    }
                }
            }
            for (Catalog.Title cached : local) {
                all.putIfAbsent(cached.id(), cached);
            }
            cards.clear();
            cards.append(new ArrayList<>(all.values()));
            if (all.isEmpty()) {
                status.setText(found == null ? error : "没有找到相关内容");
            } else {
                status.setText(found == null ? "已找到本机索引中的结果" : "找到 " + all.size() + " 项");
            }
        });
    }
}
