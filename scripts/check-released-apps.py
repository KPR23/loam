#!/usr/bin/env python3
"""Checks that the App Store versions people still have keep working after this branch's migrations.

Production migrates before Apple approves the next build, and nobody has to update. For each released
version this compares two databases, one built from its own migrations and one from this branch's, but
only the functions, tables, columns and edge functions that version's Swift code names.

    check-released-apps.py snapshot OUT.json                   describe the running local database
    check-released-apps.py compare TAG RELEASED.json NOW.json  list what TAG would lose

It doesn't see row-level security or what a function does; supabase/tests and the end-to-end flow do.
Something a released version names but never uses goes in supabase/released-app-exceptions.txt.
"""
import itertools
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXCEPTIONS = ROOT / "supabase/released-app-exceptions.txt"
DATABASE = "postgresql://postgres:postgres@127.0.0.1:54322/postgres"

SNAPSHOT = """
select json_build_object(
  'functions', (
    select coalesce(json_agg(json_build_object(
      'name', p.proname,
      'set', p.proretset,
      'returns', format_type(p.prorettype, null),
      'inputs', (
        select coalesce(json_agg(json_build_object(
          'name', a.name, 'type', format_type(a.type, null), 'optional', a.position > p.pronargs - p.pronargdefaults
        ) order by a.position), '[]')
        from (
          select p.proargnames[u.i] as name, u.type, row_number() over (order by u.i) as position
          from unnest(coalesce(p.proallargtypes, p.proargtypes::oid[])) with ordinality as u(type, i)
          where coalesce(p.proargmodes[u.i], 'i') in ('i', 'b', 'v')
        ) a
      ),
      'columns', (
        select coalesce(json_object_agg(p.proargnames[u.i], format_type(u.type, null)), '{}')
        from unnest(p.proallargtypes) with ordinality as u(type, i)
        where p.proargmodes[u.i] in ('o', 'b', 't')
      )
    )), '[]')
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
      and has_function_privilege('authenticated', p.oid, 'execute')
  ),
  'relations', (
    select coalesce(json_object_agg(c.relname, json_build_object('delete', has_table_privilege('authenticated', c.oid, 'delete'), 'columns', (
      select json_object_agg(a.attname, json_build_object(
        'type', format_type(a.atttypid, null),
        'empty', not a.attnotnull,
        'required', a.attnotnull and not a.atthasdef and a.attidentity = '',
        'can', array_remove(array[
          case when has_column_privilege('authenticated', c.oid, a.attnum, 'select') then 'select' end,
          case when has_column_privilege('authenticated', c.oid, a.attnum, 'insert') then 'insert' end,
          case when has_column_privilege('authenticated', c.oid, a.attnum, 'update') then 'update' end
        ], null)
      ))
      from pg_attribute a where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
    ))), '{}')
    from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
  ),
  'links', (
    select coalesce(json_agg(replace(c.conrelid::regclass || ' ' || c.confrelid::regclass, 'public.', '')), '[]')
    from pg_constraint c where c.contype = 'f' and c.connamespace = 'public'::regnamespace
  ),
  'enums', (
    select coalesce(json_object_agg(t.typname, (
      select json_agg(e.enumlabel order by e.enumsortorder) from pg_enum e where e.enumtypid = t.oid
    )), '{}')
    from pg_type t where t.typnamespace = 'public'::regnamespace and t.typtype = 'e'
  )
)
"""


def selected(source):
    """What the app's queries read: the tables it reads every column of, where a single column it may not read
    fails the whole request, the tables read along with another one, as in "*, payer:profile!expense_payer_fkey(name)",
    and the (table, embedded table) pairs it leaves to PostgREST to link."""
    constants = dict(re.findall(r'\blet (\w+)(?:: String)? = "([^"\n]*)"', source))
    starred, embedded_tables, embeds = set(), set(), set()
    for query in re.finditer(r'(?<!storage)\.from\(\s*"(\w+)"\s*\)(.*?)(?=\.execute\b|\.from\(|\Z)', source, re.DOTALL):
        table, calls = query.groups()
        select = re.search(r'\.select\(\s*(?:"([^"]*)"|([\w.]+)(?!\w*:))?', calls)
        if select is None:
            # Unlike an insert, these return the rows they changed.
            if re.search(r"\.(?:delete|update|upsert)\(", calls):
                starred.add(table)
            continue
        literal, name = select.groups()
        # `.select()` means "*", and so does a value this can't read, to be safe.
        columns = literal if literal is not None else constants.get((name or "").split(".")[-1], "*")
        # Innermost first; each embedded table leaves "<name>" behind for the one around it.
        while embedded := re.search(r"(\w+)((?:!\w+)*)\(([^()]*)\)", columns):
            name, hint, inner = embedded.groups()
            embedded_tables.add(name)
            if "*" in inner:
                starred.add(name)
            embeds |= {(name, child) for child in re.findall(r"<(\w+)>", inner)}
            # "!inner" and "!left" say how to join; any other hint names the foreign key.
            named = set(hint.split("!")) - {"", "inner", "left"}
            columns = columns[:embedded.start()] + ("" if named else f"<{name}>") + columns[embedded.end():]
        embeds |= {(table, child) for child in re.findall(r"<(\w+)>", columns)}
        if "*" in columns:
            starred.add(table)
    return starred, embedded_tables, embeds


def uses_of(source):
    """What the app's code asks the backend for. A storage bucket is read with `.from` too, is left out."""
    starred, embedded, embeds = selected(source)
    return {
        "functions": set(re.findall(r'\.rpc\(\s*"(\w+)"', source)),
        "relations": set(re.findall(r'(?<!storage)\.from\(\s*"(\w+)"', source)),
        "embedded": embedded,
        "starred": starred,
        "embeds": embeds,
        "edge": set(re.findall(r'functions\s*\.invoke\(\s*"([\w-]+)"', source)),
        "words": set(re.findall(r"\w+", source)),
    }


def fits(new, old):
    """Whether a value of type `new` reads and writes like one of type `old`: whole numbers may get wider."""
    sizes = ["smallint", "integer", "bigint"]
    return new == old or (new in sizes and old in sizes and sizes.index(new) > sizes.index(old))


def function_problem(old, candidates, words):
    """Why no function in `candidates` can stand in for `old`, or None when one can. The app reads the result columns in `words`."""
    if not candidates:
        return "is gone, or signed-in users may no longer call it"
    problems = []
    for new in candidates:
        inputs = {i["name"]: i for i in new["inputs"]}
        names = {i["name"] for i in old["inputs"]}
        problem = None
        for i in old["inputs"]:
            if i["name"] not in inputs:
                problem = f"no longer takes {i['name']}"
            elif not fits(inputs[i["name"]]["type"], i["type"]):
                problem = f"takes {i['name']} as {inputs[i['name']]['type']}, was {i['type']}"
            elif inputs[i["name"]]["optional"] < i["optional"]:
                problem = f"now requires {i['name']}"
        for i in new["inputs"]:
            if i["name"] not in names and not i["optional"]:
                problem = f"now requires {i['name']}"
        if old["columns"]:
            for column, kind in old["columns"].items():
                if column in words and not fits(new["columns"].get(column), kind):
                    problem = f"returns {column} as {new['columns'].get(column, 'nothing')}, was {kind}"
        elif not fits(new["returns"], old["returns"]):
            problem = f"returns {new['returns']}, was {old['returns']}"
        if new["set"] != old["set"]:
            problem = "returns a list instead of one value, or the other way round"
        if problem is None:
            return None
        problems.append(problem)
    return problems[0]


def ambiguous(call, candidates):
    """Whether two of `candidates` accept the same argument names from `call`, which PostgREST refuses to choose between."""
    def names(function, required=False):
        return {i["name"] for i in function["inputs"] if not (required and i["optional"])}

    return any(
        names(call, True) | names(a, True) | names(b, True) <= names(call) & names(a) & names(b)
        for a, b in itertools.combinations(candidates, 2)
    )


def compare(uses, old, new, edge_functions):
    """(kind, name, problem) for everything in `uses` that worked on `old` and doesn't on `new`."""
    found = []
    read_types = set()
    embedded = uses["embedded"] & old["relations"].keys()
    relations = uses["relations"] | embedded
    # PostgREST finds embedded rows through the foreign key between the two tables.
    for link in sorted(set(old["links"])):
        if link not in new["links"] and set(link.split()) <= relations and set(link.split()) & embedded:
            found.append(("link", link.replace(" ", "->"), "is gone"))
    # With a second key between them it can't tell which one to follow.
    for table, child in sorted(uses["embeds"]):
        before, after = (sum(sorted(link.split()) == sorted((table, child)) for link in side["links"]) for side in (old, new))
        if before == 1 and after > 1:
            found.append(("link", f"{table}->{child}", "is ambiguous now that a second foreign key joins the two tables"))
    for name in sorted(uses["functions"]):
        versions, candidates = ([f for f in side["functions"] if f["name"] == name] for side in (old, new))
        for before in versions:
            # A function that returns a table's rows needs that table's columns too.
            relations.add(before["returns"].removeprefix("public."))
            read_types |= {before["returns"], *(kind for column, kind in before["columns"].items() if column in uses["words"])}
            problem = function_problem(before, candidates, uses["words"])
            if problem is None and ambiguous(before, candidates) and not ambiguous(before, versions):
                problem = "has another version that takes the same arguments, so the server can't choose one"
            if problem:
                found.append(("function", name, problem))
    for name in sorted(relations & old["relations"].keys()):
        if name not in new["relations"]:
            found.append(("table", name, "is gone"))
            continue
        was, now = old["relations"][name], new["relations"][name]
        if name in uses["relations"]:
            if was["delete"] and not now["delete"]:
                found.append(("table", name, "signed-in users may no longer delete from"))
            # The app leaves out what the server fills in, so a column that starts needing a value breaks its inserts.
            if any("insert" in column["can"] for column in was["columns"].values()):
                for column, after in sorted(now["columns"].items()):
                    if after["required"] and not was["columns"].get(column, {"required": False})["required"]:
                        found.append(("column", f"{name}.{column}", "now needs a value on every insert"))
        # `select *` fails as a whole when signed-in users may not read one of the columns.
        if name in uses["starred"] and all("select" in column["can"] for column in was["columns"].values()):
            for column, after in sorted(now["columns"].items()):
                # The loop below reports the old columns the app names.
                named = column in was["columns"] and column in uses["words"]
                if "select" not in after["can"] and not named:
                    found.append(("column", f"{name}.{column}", "can't be read by signed-in users, which breaks select *"))
        for column, before in sorted(was["columns"].items()):
            if column not in uses["words"]:
                continue
            read_types.add(before["type"])
            after = now["columns"].get(column)
            if after is None:
                found.append(("column", f"{name}.{column}", "is gone"))
            elif not fits(after["type"], before["type"]):
                found.append(("column", f"{name}.{column}", f"is {after['type']}, was {before['type']}"))
            elif after["empty"] and not before["empty"]:
                found.append(("column", f"{name}.{column}", "can now be empty, which fails the whole list if the app expects a value"))
            elif lost := [p for p in before["can"] if p not in after["can"]]:
                found.append(("column", f"{name}.{column}", f"lost {', '.join(lost)} for signed-in users"))
    read_types = {kind.removeprefix("public.").removesuffix("[]") for kind in read_types}
    for name, labels in sorted(old["enums"].items()):
        # The app's own enums know only the values of their time, and one unknown value fails the whole list.
        for label in new["enums"].get(name, []):
            if label not in labels and name in read_types:
                found.append(("enum", f"{name}.{label}", "is a value that version can't read"))
        for label in labels:
            if label not in new["enums"].get(name, []) and label in uses["words"]:
                found.append(("enum", f"{name}.{label}", "is gone"))
    for name in sorted(uses["edge"] - edge_functions):
        found.append(("edge", name, "is gone"))
    return found


def version(tag):
    return tuple(int(part) for part in tag.removeprefix("v").split("."))


def exceptions(text, tag):
    """Lines are `kind name last-version reason`; each covers that version and the ones before it."""
    allowed = set()
    for line in text.splitlines():
        line = line.split("#")[0].strip()
        if not line:
            continue
        kind, name, last, _reason = line.split(maxsplit=3)
        if version(tag) <= version(last):
            allowed.add((kind, name))
    return allowed


def git(*arguments):
    return subprocess.run(["git", *arguments], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def swift_source(tag):
    files = git("ls-tree", "-r", "--name-only", tag, "--", "Loam", "LoamMessages").splitlines()
    return "\n".join(git("show", f"{tag}:{file}") for file in files if file.endswith(".swift"))


def main(arguments):
    if len(arguments) == 2 and arguments[0] == "snapshot":
        command = ["psql", DATABASE, "--no-psqlrc", "--tuples-only", "--no-align", "--set=ON_ERROR_STOP=1", "--command", SNAPSHOT]
        out = subprocess.run(command, check=True, capture_output=True, text=True).stdout
        Path(arguments[1]).write_text(json.dumps(json.loads(out)))
        return 0
    if len(arguments) != 4 or arguments[0] != "compare":
        print(__doc__, file=sys.stderr)
        return 2
    tag = arguments[1]
    old, new = (json.loads(Path(file).read_text()) for file in arguments[2:])
    uses = uses_of(swift_source(tag))
    if not uses["functions"] & {f["name"] for f in old["functions"]}:
        print(f"{tag}: found none of its functions, so this check no longer reads the app's code", file=sys.stderr)
        return 1
    edge = {p.parent.name for p in (ROOT / "supabase/functions").glob("*/index.ts")}
    allowed = exceptions(EXCEPTIONS.read_text() if EXCEPTIONS.exists() else "", tag)
    problems = [p for p in compare(uses, old, new, edge) if p[:2] not in allowed]
    for kind, name, problem in problems:
        print(f"::error::Loam {tag} uses the {kind} {name}, which {problem}")
    print(f"{tag}: {len(uses['functions'])} functions, {len(uses['relations'])} tables, {len(problems)} problems")
    if problems:
        print("Keep it working until that version is out of use, or, if the app never reaches it, add it to "
              "supabase/released-app-exceptions.txt with the reason.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
