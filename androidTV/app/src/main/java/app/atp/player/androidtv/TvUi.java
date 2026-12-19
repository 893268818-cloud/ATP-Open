package app.atp.player.androidtv;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.StateListDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/** 电视统一的焦点、文字和控件尺寸。 */
final class TvUi {
    static final int INK = 0xfff1f2f5;
    static final int MUTED = 0xffaab2c1;
    static final int BASE = 0xff101216;
    static final int PANEL = 0xff222631;
    static final int GOLD = 0xffffba54;
    static final int DARK_INK = 0xff241703;
    static final int MATCH = ViewGroup.LayoutParams.MATCH_PARENT;
    static final int WRAP = ViewGroup.LayoutParams.WRAP_CONTENT;
    private final Context context;

    TvUi(Context context) {
        this.context = context;
    }

    int dp(float value) {
        return Math.round(value * context.getResources().getDisplayMetrics().density);
    }

    LinearLayout column() {
        LinearLayout layout = new LinearLayout(context);
        layout.setOrientation(LinearLayout.VERTICAL);
        return layout;
    }

    LinearLayout row() {
        LinearLayout layout = new LinearLayout(context);
        layout.setGravity(Gravity.TOP);
        return layout;
    }

    TextView text(CharSequence value, int size, int color, boolean bold) {
        TextView label = new TextView(context);
        label.setText(value);
        label.setTextColor(color);
        label.setTextSize(size);
        if (bold) {
            label.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        }
        return label;
    }

    Button button(CharSequence label, Runnable action) {
        Button button = new Button(context);
        button.setAllCaps(false);
        button.setText(label);
        button.setTextSize(14);
        button.setMinWidth(0);
        button.setMinimumWidth(0);
        button.setMinHeight(dp(40));
        button.setMinimumHeight(dp(40));
        button.setGravity(Gravity.CENTER);
        button.setPadding(dp(10), dp(6), dp(10), dp(6));
        button.setStateListAnimator(null);
        button.setBackground(buttonBackground());
        button.setTextColor(new ColorStateList(new int[][]{
                {android.R.attr.state_focused}, {android.R.attr.state_selected}, {}
        }, new int[]{DARK_INK, GOLD, INK}));
        button.setOnClickListener(view -> action.run());
        return button;
    }

    private StateListDrawable buttonBackground() {
        StateListDrawable background = new StateListDrawable();
        background.addState(new int[]{android.R.attr.state_focused}, fill(GOLD, 7));
        background.addState(new int[]{android.R.attr.state_selected}, outline(PANEL, GOLD, 1, 7));
        background.addState(new int[]{}, fill(PANEL, 7));
        return background;
    }

    GradientDrawable fill(int color, int radius) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(color);
        shape.setCornerRadius(dp(radius));
        return shape;
    }

    GradientDrawable outline(int color, int stroke, int width, int radius) {
        GradientDrawable shape = fill(color, radius);
        shape.setStroke(dp(width), stroke);
        return shape;
    }

    StateListDrawable posterSelector() {
        StateListDrawable selector = new StateListDrawable();
        selector.addState(new int[]{android.R.attr.state_focused}, outline(Color.TRANSPARENT, GOLD, 2, 8));
        selector.addState(new int[]{android.R.attr.state_pressed}, outline(Color.TRANSPARENT, GOLD, 2, 8));
        selector.addState(new int[]{}, fill(Color.TRANSPARENT, 8));
        return selector;
    }

    void gap(LinearLayout layout, int height) {
        layout.addView(new View(context), new LinearLayout.LayoutParams(1, dp(height)));
    }

    void cell(LinearLayout row, View view, float weight) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(0, WRAP, weight);
        if (row.getChildCount() > 0) {
            params.leftMargin = dp(7);
        }
        row.addView(view, params);
    }

    void label(LinearLayout layout, String name) {
        TextView label = text(name, 19, INK, true);
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            label.setAccessibilityHeading(true);
        }
        layout.addView(label);
        gap(layout, 5);
    }
}
