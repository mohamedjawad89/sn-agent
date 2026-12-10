package desk.itsm.common.sn;

import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;

import desk.itsm.common.ToolError;

/**
 * Builds a {@code sysparm_query} from AND terms only. Values are escaped ({@code ^} becomes {@code ^^});
 * a value holding {@code ^OR}, {@code ^NQ} or a line break is refused ({@code INVALID_ARGUMENT}), so tool input
 * can never widen a query. There is deliberately no OR: the store sends two queries and merges them.
 */
public final class QueryEncoder {

    private static final Pattern FIELD = Pattern.compile("[a-z0-9_]+(\\.[a-z0-9_]+)?");
    private final List<String> terms = new ArrayList<>();

    private QueryEncoder() {
    }

    public static QueryEncoder query() {
        return new QueryEncoder();
    }

    public QueryEncoder eq(String field, String value) {
        return term(field, "=", value);
    }

    public QueryEncoder ne(String field, String value) {
        return term(field, "!=", value);
    }

    public QueryEncoder like(String field, String value) {
        return term(field, "LIKE", value);
    }

    public QueryEncoder gte(String field, String value) {
        return term(field, ">=", value);
    }

    public QueryEncoder in(String field, Collection<String> values) {
        return term(field, "IN", list(values));
    }

    public QueryEncoder notIn(String field, Collection<String> values) {
        return term(field, "NOT IN", list(values));
    }

    public QueryEncoder isEmpty(String field) {
        terms.add(field(field) + "ISEMPTY");
        return this;
    }

    public QueryEncoder orderBy(String field) {
        terms.add("ORDERBY" + field(field));
        return this;
    }

    public QueryEncoder orderByDesc(String field) {
        terms.add("ORDERBYDESC" + field(field));
        return this;
    }

    public String encode() {
        return String.join("^", terms);
    }

    @Override
    public String toString() {
        return encode();
    }

    private QueryEncoder term(String field, String op, String value) {
        terms.add(field(field) + op + value(value));
        return this;
    }

    private static String list(Collection<String> values) {
        List<String> out = new ArrayList<>();
        for (String v : values) {
            if (v.contains(",")) {
                throw ToolError.invalid("a list value may not contain a comma");
            }
            out.add(v);
        }
        return String.join(",", out);
    }

    private static String field(String f) {
        if (f == null || !FIELD.matcher(f).matches()) {
            throw new IllegalArgumentException("not a field name: " + f);
        }
        return f;
    }

    /** One escaped value; refuses query operators and line breaks. */
    public static String value(String v) {
        if (v == null) {
            throw ToolError.invalid("a query value is missing");
        }
        if (v.indexOf('\n') >= 0 || v.indexOf('\r') >= 0) {
            throw ToolError.invalid("a query value may not contain a line break");
        }
        String upper = v.toUpperCase(Locale.ROOT);
        if (upper.contains("^OR") || upper.contains("^NQ")) {
            throw ToolError.invalid("a query value may not contain ^OR or ^NQ");
        }
        return v.replace("^", "^^");
    }
}
