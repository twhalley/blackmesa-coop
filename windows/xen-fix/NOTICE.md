# Where these four files come from

`bm_c4a1c1.edt`, `bm_c4a2b.edt`, `bm_c4a2c.edt` and `bm_c4a3a.edt` are map
configs from [SourceCoop](https://github.com/ampreeT/SourceCoop), release
v1.7-beta1 (build 597), modified on 21 December 2026 by applying SourceCoop
[pull request #382](https://github.com/ampreeT/SourceCoop/pull/382) by
jokurino (commit c90f004). They are SourceCoop's work, not this project's,
and stay under SourceCoop's licence, the GNU General Public License v3.0
(`LICENSES/GPL-3.0.txt`).

SourceCoop 1.7-beta1 points at checkpoint entities that Black Mesa's November
2026 maps no longer contain, which breaks four Xen maps (SourceCoop issues
#378 and #381). Pull request #382 corrects the entity ids and comments out two
checkpoints.

The Linux installer applies the same change as a patch
(`container/patches/sourcecoop-pr382-xen-checkpoints.patch`). Windows has no
`patch` tool, so the Windows installer copies these already-corrected files
instead. Both routes are checked against the same SHA-256 pins in
`container/pins/`, and both leave the files alone unless the installed ones
are exactly the known-broken versions.
