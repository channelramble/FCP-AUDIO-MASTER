#!/bin/zsh -f
# handoff.zsh [file]
#
# Puts a text (from the file, or from what is piped in) into "Right now" in AGENTS.md on main, stamps it with
# the time and pushes it. Every agent runs it at least every ten minutes while it works, and once more before
# it stops: the owner's standing order, see "Start here" in AGENTS.md.
#
# It works from any branch and in any state of the working copy, which it leaves alone: the change is made in a
# working copy of its own that goes away again. The same text twice makes no second commit.
#
# The repository is public. The text and the lines a push would add to main are held against a list of private
# words that is not in here (~/.config/fcp-toolkit/private-words, one pattern for grep -E on a line, or the file
# in FCP_TOOLKIT_PRIVATE_WORDS). A hit stops it. Without a list it stops too, unless you say --checked: then you
# have read the text for names, addresses, paths, project names and signing details yourself.
#
# HANDOFF_BY="Name <mail>" adds a Co-Authored-By line to the commit.
emulate -L zsh
setopt err_exit pipe_fail no_unset

checked=0; [[ ${1:-} == --checked ]] && { checked=1; shift }
repo=$(git -C ${0:A:h} rev-parse --show-toplevel)
text=$(cat -- ${1:-/dev/stdin})
[[ -n ${text//[[:space:]]/} ]] || { print -u2 "There is no text to write."; exit 1 }
[[ $text != *'<!-- '*'now -->'* ]] || { print -u2 "Leave the two marks out of the text."; exit 1 }

words=${FCP_TOOLKIT_PRIVATE_WORDS:-$HOME/.config/fcp-toolkit/private-words}
if [[ -s $words ]]; then
    if print -r -- $text | grep -niE -f $words >&2; then
        print -u2 "Private words, see above. Nothing was written."; exit 1
    fi
elif (( ! checked )); then
    print -u2 "No list of private words ($words). Read the text once more, this file is public, and add --checked."; exit 1
fi

work=$(mktemp -d)/main
trap 'git -C $repo worktree remove --force $work 2>/dev/null || true' EXIT
for try in 1 2 3; do
    git -C $repo fetch -q origin main
    if [[ -d $work ]]; then git -C $work checkout -q --detach origin/main; else git -C $repo worktree add -q --detach $work origin/main; fi
    TEXT=$text STAMP="$(date '+%Y-%m-%d %H:%M %Z')" perl -0777 -e '
        open(F, "<", $ARGV[0]) or die; my $s = <F>; close F; my ($t, $at) = @ENV{"TEXT", "STAMP"}; $t =~ s/\s+\z//;
        $s =~ /(<!-- now -->\n)(.*?)(<!-- \/now -->)/s or die "The two marks of \"Right now\" are not in AGENTS.md.\n";
        my ($a, $old, $b, $from, $to) = ($1, $2, $3, $-[0], $+[0]); my $was = $old; $was =~ s/\A\*\*Written [^\n]*\n+//; $was =~ s/\s+\z//;
        exit 3 if $was eq $t;
        substr($s, $from, $to - $from) = $a . "**Written $at.**\n\n$t\n" . $b;
        open(F, ">", $ARGV[0]) or die; print F $s; close F' $work/AGENTS.md && done=0 || done=$?
    (( done == 3 )) && { print "Nothing new since the last time."; exit 0 }
    (( done == 0 )) || exit 1
    message="Handoff: where things are at $(date '+%H:%M')"
    [[ -n ${HANDOFF_BY:-} ]] && message+=$'\n\n'"Co-Authored-By: $HANDOFF_BY"
    git -C $work -c user.name="$(git -C $repo log -1 --format=%an origin/main)" -c user.email="$(git -C $repo log -1 --format=%ae origin/main)" commit -q -m $message -- AGENTS.md
    if git -C $work push -q origin HEAD:main; then print "Pushed $(git -C $work log -1 --format='%h %s')"; exit 0; fi
    print -u2 "Somebody else pushed meanwhile, trying again."
    git -C $work reset -q --hard origin/main
done
print -u2 "Could not push."; exit 1
