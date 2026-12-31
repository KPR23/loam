import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("check", Path(__file__).parents[1] / "check-released-apps.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def function(name="save", inputs=(("p_id", "uuid", False),), returns="uuid", columns=None):
    return {"name": name, "set": False, "returns": returns, "columns": columns or {},
            "inputs": [{"name": n, "type": t, "optional": o} for n, t, o in inputs]}


def database(functions=(), columns=None, enums=None, delete=True, required=(), empty=(), links=()):
    relations = {"expense": {"delete": delete, "columns": {
        c: {"type": t, "can": can, "required": c in required, "empty": c in empty} for c, (t, can) in columns.items()
    }}} if columns else {}
    return {"functions": list(functions), "relations": relations, "enums": enums or {}, "links": list(links)}


USES = check.uses_of('''
    client.rpc("save", params: P()); client
        .from("expense").select("title")
    client.storage.from("avatars"); client.functions.invoke("scan-receipt", options: o)
    client.rpc(
        "remove"
    )
''')


class CheckReleasedApps(unittest.TestCase):
    def problems(self, old, new, edge=("scan-receipt",)):
        return [(kind, name) for kind, name, _ in check.compare(USES, old, new, set(edge))]

    def test_reads_names_from_swift(self):
        self.assertEqual(USES["functions"], {"save", "remove"})
        self.assertEqual(USES["relations"], {"expense"})
        self.assertEqual(USES["edge"], {"scan-receipt"})

    def test_additions_are_fine(self):
        old = database([function()], {"title": ("text", ["select"])})
        new = database([function(inputs=(("p_id", "uuid", False), ("p_note", "text", True)))],
                       {"title": ("text", ["select"]), "note": ("text", ["select"])})
        self.assertEqual(self.problems(old, new), [])

    def test_function_changes_that_break_the_app(self):
        old = database([function()])
        for new in (
            [],
            [function(inputs=())],
            [function(inputs=(("p_id", "text", False),))],
            [function(inputs=(("p_id", "uuid", False), ("p_note", "text", False)))],
            [function(returns="void")],
        ):
            self.assertEqual(self.problems(old, database(new)), [("function", "save")])

    def test_a_matching_overload_is_enough(self):
        self.assertEqual(self.problems(database([function()]), database([function(inputs=()), function()])), [])

    def test_a_competing_overload_breaks_the_call(self):
        def overload(*inputs):
            return self.problems(database([function()]), database([function(), function(inputs=inputs)]))
        self.assertEqual(overload(("p_id", "text", False)), [("function", "save")])
        self.assertEqual(overload(("p_id", "uuid", False), ("p_note", "text", True)), [("function", "save")])
        self.assertEqual(overload(("p_id", "uuid", False), ("p_note", "text", False)), [])
        both = database([function(), function(inputs=(("p_id", "text", False),))])
        self.assertEqual(self.problems(both, both), [])

    def test_result_columns_may_only_grow(self):
        old = database([function(columns={"title": "uuid"})])
        self.assertEqual(self.problems(old, database([function(columns={"title": "uuid", "x": "text"})])), [])
        self.assertEqual(self.problems(old, database([function(columns={"x": "text"})])), [("function", "save")])
        unread = database([function(columns={"title": "uuid", "never_read": "uuid"})])
        self.assertEqual(self.problems(unread, old), [])

    def test_columns(self):
        old = database(columns={"title": ("text", ["select"]), "unused_by_app": ("text", ["select"])})
        self.assertEqual(self.problems(old, database(columns={"title": ("text", ["select"])})), [])
        self.assertEqual(self.problems(old, database(columns={"title": ("text", [])})), [("column", "expense.title")])
        self.assertEqual(self.problems(old, database()), [("table", "expense")])

    def test_deleting_must_stay_allowed(self):
        columns = {"title": ("text", ["select"])}
        self.assertEqual(self.problems(database(columns=columns), database(columns=columns, delete=False)), [("table", "expense")])

    def test_inserts_must_not_need_more(self):
        old = {"title": ("text", ["insert"]), "created_at": ("date", [])}
        self.assertEqual(self.problems(database(columns=old), database(columns=old)), [])
        self.assertEqual(self.problems(database(columns=old), database(columns=old, required=["created_at"])), [("column", "expense.created_at")])
        added = {**old, "note": ("text", ["insert"])}
        self.assertEqual(self.problems(database(columns=old), database(columns=added)), [])
        self.assertEqual(self.problems(database(columns=old), database(columns=added, required=["note"])), [("column", "expense.note")])

    def test_embedded_tables_are_checked(self):
        uses = check.uses_of('.from("parent").select("id, item:expense!item_fkey(title, note(id))").execute()')
        self.assertEqual(uses["embedded"], {"expense", "note"})
        self.assertEqual(check.uses_of("case expense(Expense)")["embedded"], set())
        old, new = database(columns={"title": ("text", ["select"])}), database()
        self.assertEqual([p[:2] for p in check.compare(uses, old, new, set())], [("table", "expense")])

    def test_embedding_needs_the_foreign_key(self):
        uses = check.uses_of('client.from("parent").select("id, expense(title)")')
        columns = {"title": ("text", ["select"])}
        old = database(columns=columns, links=["expense parent"])
        self.assertEqual(check.compare(uses, old, old, set()), [])
        self.assertEqual([p[:2] for p in check.compare(uses, old, database(columns=columns), set())], [("link", "expense->parent")])

    def test_a_second_foreign_key_makes_embedding_ambiguous(self):
        one = database(links=["expense category"])
        for new in (["expense category"] * 2, ["expense category", "category expense"]):
            for select, broken in {"id, category(name)": True, "id, category!inner(name)": True, "id, category!a_fkey(name)": False, "id": False}.items():
                uses = check.uses_of(f'client.from("expense").select("{select}").execute()')
                found = [p[:2] for p in check.compare(uses, one, database(links=new), set())]
                self.assertEqual(found, [("link", "expense->category")] if broken else [], select)

    def test_embedded_tables_keep_their_parent(self):
        _, _, embeds = check.selected('.from("a").select("*, b(*, c(id)), x:d!d_fkey(e(id)), c(id)").execute()')
        self.assertEqual(embeds, {("a", "b"), ("b", "c"), ("d", "e"), ("a", "c")})

    def test_a_hidden_column_breaks_select_star(self):
        old = {"title": ("text", ["select"])}
        new = database(columns={**old, "secret": ("text", [])})
        self.assertEqual(self.problems(database(columns=old), new), [])
        star = check.uses_of('client.from("expense").select("*")')
        self.assertEqual([p[:2] for p in check.compare(star, database(columns=old), new, set())], [("column", "expense.secret")])

    def test_a_hidden_column_breaks_select_star_even_if_the_app_uses_its_name(self):
        star = check.uses_of('client.from("expense").select("*").execute(); let status = title')
        old = {"title": ("text", ["select"])}
        new = database(columns={**old, "status": ("text", [])})
        self.assertEqual([p[:2] for p in check.compare(star, database(columns=old), new, set())], [("column", "expense.status")])
        hidden = database(columns={"title": ("text", [])})
        self.assertEqual([p[:2] for p in check.compare(star, database(columns=old), hidden, set())], [("column", "expense.title")])

    def test_star_belongs_to_the_table_it_is_selected_from(self):
        for source, starred in {
            '.from("a").select("id").execute(); client.from("b").select("*").execute()': {"b"},
            '.from("a").select("id, b(*, c(id)), x:d!d_fkey(*)").execute()': {"b", "d"},
            'let columns = "*, b(id)"; .from("a").select(Self.columns, count: .exact).execute()': {"a"},
            '.from("a").select().execute(); .from("b").select(count: .exact).execute()': {"a", "b"},
            '.from("a").select(unknown).execute()': {"a"},
            '.from("a").delete().eq("id", value: id).execute(); .from("b").insert(row).execute()': {"a"},
            '.from("a").update(row).eq("id", value: id).select("id").execute()': set(),
        }.items():
            self.assertEqual(check.selected(source)[0], starred, source)

    def test_whole_numbers_may_get_wider(self):
        def column(kind):
            return database([function(returns=kind)], {"title": (kind, ["select"])})
        self.assertEqual(self.problems(column("integer"), column("bigint")), [])
        self.assertEqual(self.problems(column("bigint"), column("integer")), [("function", "save"), ("column", "expense.title")])

    def test_a_column_may_not_become_empty(self):
        columns = {"title": ("text", ["select"]), "never_read": ("text", ["select"])}
        self.assertEqual(self.problems(database(columns=columns), database(columns=columns, empty=["title", "never_read"])), [("column", "expense.title")])
        self.assertEqual(self.problems(database(columns=columns, empty=["title"]), database(columns=columns)), [])

    def test_the_app_cant_read_new_enum_values(self):
        def with_enum(kind, *labels, column="title"):
            return database([], {column: (kind, ["select"])}, enums={"mood": list(labels)})
        for kind in ("mood", "mood[]"):
            self.assertEqual(self.problems(with_enum(kind, "good"), with_enum(kind, "good", "bad")), [("enum", "mood.bad")])
        unread = [with_enum("mood", *labels, column="never_read") for labels in (["good"], ["good", "bad"])]
        self.assertEqual(self.problems(*unread), [])
        returned = [database([function(columns={"title": "mood"})], enums={"mood": labels}) for labels in (["good"], ["good", "bad"])]
        self.assertEqual(self.problems(*returned), [("enum", "mood.bad")])

    def test_edge_functions(self):
        self.assertEqual(self.problems(database(), database(), edge=()), [("edge", "scan-receipt")])

    def test_exceptions_end_with_their_version(self):
        text = "# note\nfunction save v1.2.4 no screen calls it\n"
        self.assertEqual(check.exceptions(text, "v1.2.3"), {("function", "save")})
        self.assertEqual(check.exceptions(text, "v1.3.0"), set())


if __name__ == "__main__":
    unittest.main()
