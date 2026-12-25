"""dark_category: what kind of change a pull request is, by the rules of the dark merge.

This file is a library. It has no entry point, reads nothing, writes nothing and
calls no tool. dark-judge, dark-sample (and so dark-merge) and the metrics tool
load it by its path; none of them imports it from the search path.

The rules file scripts/factory/dark-rules.yaml defines the categories (the key
'categories'): a list of {name, dark, kinds}.

  name   the name of the category: lower case letters, digits and '_', starting
         with a letter, once in the list, and never one of the two marks below
  dark   true: the category is used by the dark merge. false: a candidate, which
         the metrics show as a value and nothing more. The dark merge is judged
         by dark-judge from the 'allow' lists of the products only; it never reads
         'categories' except to check their shape, so a candidate cannot widen
         what is merged. Making a candidate a used one is a commit to the rules
         file by hand (the paths go into 'allow' in the same commit).
  kinds  the kinds a pull request must have, all of them and no other: every
         changed path has one kind, and the set of the kinds of the changed paths
         is compared with this list as a set. The kinds are 'test' and 'doc'
         (the kinds of the 'allow' lists), 'dep' (a dependency file, told by its
         name: DEP_FILE_NAMES; one that 'allow' gives as a test or a document
         stays that) and, for a candidate, the kinds a product names in
         'candidate_paths'. A used category with 'dep' has no
         other kind: a lock update is never merged together with anything else.

A product may have 'candidate_paths': a list written like 'allow' (a file or a
directory with extensions), each with a 'kind' that is a label of the same form as
a name and is neither 'test', 'doc' nor 'dep'. They only give kinds to paths that 'allow'
does not allow; path_kind never reads them. The deny lists of the product (deny_paths,
deny_names, deny_dirs) apply to both.

No two categories have the same kinds, so a pull request fits at most one category:
it cannot fit a used and a candidate category at once. (Were that ever changed, the
rule would be: a used category before a candidate, then the order of the list.)

The path kind (path_kind) is the reading dark-judge judges with. It is here, once,
and dark-judge and dark-sample use this one.

Calling categorize(rules, project, files):

  rules    the dict read from dark-rules.yaml (strict yaml). The categories and
           the 'candidate_paths' are checked on every call (check_categories); the
           rest is read as it is, by the same rules dark-judge reads.
  project  the id of the product: a key of rules['products'], or for a dependency change one
           that only rules['product_traits'] names (dependency_product)
  files    a list of the changed files of the pull request, each a dict with a text
           'filename' ('status' and the rest are not read)
  returns  a tuple (category, use):
             (name, "dark")      a category of the rules, used by the dark merge
             (name, "candidate") a category of the rules, not used by the dark merge
             ("outside_categories", None)    no category fits: a path is denied or
                                             of no kind, or the kinds fit no category,
                                             or there is no file
             ("product_not_in_rules", None)  the rules do not list the product (a product that
                                             only 'product_traits' names is listed for a change
                                             of dependency files and for no other)
           The two marks are fixed here (OUTSIDE, NOT_IN_RULES). No category may
           be named like one.
  raises   ValueError when the rules cannot be read in this form (for example rules
           from before the categories) or the files are not a list of named files.
           Nothing else is raised and nothing is written.

The same rules and files always give the same answer.
"""
import re

OUTSIDE = "outside_categories"
NOT_IN_RULES = "product_not_in_rules"
MARKS = (OUTSIDE, NOT_IN_RULES)
ALLOW_KINDS = ("test", "doc", "dep")  # the kinds a used category may hold; no candidate may take one
# a file of one of these names, in any directory, is a dependency file
DEP_FILE_NAMES = frozenset(("composer.json", "composer.lock", "go.mod", "go.sum",
                            "package.json", "package-lock.json"))
LABEL_RE = re.compile(r"[a-z][a-z0-9_]*")
# the entry of a product that 'products' does not name: no path is allowed or denied, so nothing but a
# dependency file has a kind
NO_PRODUCT_ENTRY = {"allow": [], "deny_paths": [], "deny_names": [], "deny_dirs": []}
CATEGORY_KEYS = {"name", "dark", "kinds"}


def is_label(value):
    return type(value) is str and LABEL_RE.fullmatch(value) is not None


def is_category_name(value):
    """A name that a ledger entry or the rules may hold as a category."""
    return is_label(value) and value not in MARKS


# ---------------------------------------------------------------- path kinds

def denied(path, product):
    parts = path.split("/")
    folded = path.casefold()
    if folded in {p.casefold() for p in product["deny_paths"]}:
        return True
    if parts[-1].casefold() in {n.casefold() for n in product["deny_names"]}:
        return True
    denied_dirs = {d.casefold() for d in product["deny_dirs"]}
    return any(part.casefold() in denied_dirs for part in parts[:-1])


def matched_kinds(path, entries):
    """The kinds of the entries that the path matches, in the order of the entries."""
    parts = path.split("/")
    kinds = []
    for entry in entries:
        if "path" in entry:
            if path == entry["path"]:
                kinds.append(entry["kind"])
            continue
        prefix = entry["dir"] + "/"
        if not path.startswith(prefix):
            continue
        if not entry["recursive"] and "/" in path[len(prefix):]:
            continue
        if any(parts[-1].endswith("." + ext) for ext in entry["extensions"]):
            kinds.append(entry["kind"])
    return kinds


def path_kind(path, product):
    """'test', 'doc', 'dep' or None (not allowed) for one changed path.

    Only the name of the file, the 'allow' list and the deny lists of the product
    are read. A path that 'allow' gives as a test or a document is that, whatever
    its name (the made-up applications among the tests hold a composer.json);
    every other dependency file is 'dep'. ('dep' entries are of rules of before,
    which are still read by their commits: they give nothing of their own.)
    """
    if denied(path, product):
        return None
    kinds = set(matched_kinds(path, product["allow"]))
    if "test" in kinds:
        return "test"
    if "doc" in kinds:
        return "doc"
    return "dep" if path.rsplit("/", 1)[-1] in DEP_FILE_NAMES else None


def path_class(path, product):
    """The kind of a path for the categories: its allow kind, else its candidate kind, else None."""
    kind = path_kind(path, product)
    if kind is not None:
        return kind
    if denied(path, product):
        return None
    kinds = matched_kinds(path, product.get("candidate_paths", []))
    return kinds[0] if kinds else None


# ------------------------------------------------------------------- checking

def check_candidate_paths(entries):
    """Raise ValueError unless the entries are a well formed 'candidate_paths'."""
    if type(entries) is not list or not entries:
        raise ValueError("candidate_paths is not a non-empty list")
    for entry in entries:
        if type(entry) is not dict or not is_label(entry.get("kind")) or entry["kind"] in ALLOW_KINDS:
            raise ValueError("a candidate path has a bad kind")
        if set(entry) == {"kind", "path"}:
            if type(entry["path"]) is not str or not entry["path"]:
                raise ValueError("a candidate path has a bad path")
            continue
        if set(entry) != {"kind", "dir", "recursive", "extensions"}:
            raise ValueError("a candidate path has a bad shape")
        directory, extensions = entry["dir"], entry["extensions"]
        if type(directory) is not str or not directory or directory.startswith("/") \
                or directory.endswith("/") or type(entry["recursive"]) is not bool \
                or type(extensions) is not list or not extensions \
                or not all(type(ext) is str and ext and "." not in ext and "/" not in ext
                           for ext in extensions):
            raise ValueError("a candidate path has a bad directory or extensions")


def candidate_kinds(products):
    kinds = set()
    for product in products.values():
        if "candidate_paths" in product:
            check_candidate_paths(product["candidate_paths"])
            kinds.update(entry["kind"] for entry in product["candidate_paths"])
    return kinds


def check_categories(rules):
    """Raise ValueError unless 'categories' (and every 'candidate_paths') are well formed."""
    if type(rules) is not dict or type(rules.get("products")) is not dict:
        raise ValueError("the rules have no products")
    if not all(type(p) is dict for p in rules["products"].values()):
        raise ValueError("a product of the rules is not a mapping")
    known = set(ALLOW_KINDS) | candidate_kinds(rules["products"])
    categories = rules.get("categories")
    if type(categories) is not list:
        raise ValueError("the rules have no list of categories")
    names, sets = set(), set()
    for category in categories:
        if type(category) is not dict or set(category) != CATEGORY_KEYS:
            raise ValueError("a category does not have exactly name, dark and kinds")
        name, dark, kinds = category["name"], category["dark"], category["kinds"]
        if not is_category_name(name) or name in names:
            raise ValueError("a category has a bad or repeated name")
        if type(dark) is not bool:
            raise ValueError("a category has a 'dark' that is not true or false")
        if type(kinds) is not list or not kinds or not all(is_label(k) for k in kinds) \
                or len(set(kinds)) != len(kinds):
            raise ValueError("a category has bad kinds")
        if not set(kinds) <= known:
            raise ValueError("a category names a kind that nothing gives")
        if dark and not set(kinds) <= set(ALLOW_KINDS):
            raise ValueError("a used category names a kind that 'allow' does not give")
        if dark and "dep" in kinds and len(kinds) != 1:
            raise ValueError("a used category mixes 'dep' with another kind")
        if frozenset(kinds) in sets:
            raise ValueError("two categories have the same kinds")
        names.add(name)
        sets.add(frozenset(kinds))


# ---------------------------------------------------------------- categorizing

def dependency_product(rules, project):
    """The entry the paths of a dependency change of this product are read by, or None.

    Its entry of 'products'; NO_PRODUCT_ENTRY when only 'product_traits' names it; None when
    neither does. A change that is not one of dependency files only is read by 'products' alone.
    """
    product = rules["products"].get(project)
    traits = rules.get("product_traits")
    if product is None and type(traits) is dict and project in traits:
        return NO_PRODUCT_ENTRY
    return product


def categorize(rules, project, files):
    """Return (category, use); see the head of this file."""
    check_categories(rules)
    product = dependency_product(rules, project)
    if product is None:
        return NOT_IN_RULES, None
    if type(files) is not list or not all(
            type(item) is dict and type(item.get("filename")) is str for item in files):
        raise ValueError("the files are not a list of named files")
    try:
        classes = {path_class(item["filename"], product) for item in files}
    except (KeyError, TypeError, AttributeError):
        raise ValueError("the product of the rules cannot be read")
    if project not in rules["products"] and classes != {"dep"}:
        return NOT_IN_RULES, None
    if not classes or None in classes:
        return OUTSIDE, None
    for category in rules["categories"]:
        if set(category["kinds"]) == classes:
            return category["name"], "dark" if category["dark"] else "candidate"
    return OUTSIDE, None
