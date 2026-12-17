def _big_impl(rctx):
    rctx.extract(rctx.attr.archive)
    return rctx.repo_metadata(reproducible = True)

big = repository_rule(_big_impl, attrs = {"archive": attr.string()})
