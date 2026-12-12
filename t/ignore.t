use v5.26;
use warnings;
use feature qw(signatures);
use Test2::V0;
no warnings qw(experimental::signatures);

use Cwd ();
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Perlier::Ignore;

my $dir = Cwd::abs_path(tempdir(CLEANUP => 1));
sub put ($file, $text = "1;\n") {
  make_path("$dir/" . ($file =~ s{/?[^/]+\z}{}r));
  open my $fh, '>', "$dir/$file" or die $!;
  print {$fh} $text;
}
put($_) for qw(
  lib/A.pm lib/B.pm lib/gen/C.pm t/lines.t t/fixtures/x.pl t/fixtures/keep.pl
  sub/lines.t local/lib/X.pm
);
put('.perlierignore', <<~'IGNORE');
  # files whose __LINE__ moves
  /t/lines.t
  fixtures/
  !t/fixtures/keep.pl
  gen
  lib/[B]*.pm
  \#literal
  IGNORE
put('.gitignore', "/local/\n");

my $ignore = Perlier::Ignore->new(
  "$dir/.gitignore",
  "$dir/.perlierignore",
  "$dir/missing",
);
is({ map { $_ => $ignore->ignores("$dir/$_") } qw(
    lib/A.pm lib/B.pm lib/gen/C.pm t/lines.t sub/lines.t t/fixtures/x.pl
    t/fixtures/keep.pl local/lib/X.pm
  ) }, { 'lib/A.pm' => F(), 'lib/B.pm' => T(), 'lib/gen/C.pm' => T(), 't/lines.t' => T(), 'sub/lines.t' => F(), 't/fixtures/x.pl' => T(), 't/fixtures/keep.pl' => T(), 'local/lib/X.pm' => T() }, 'anchored and floating patterns, directories, and an ignored directory wins over !');

put('broken', "ok\n{a\n");
like(
  dies { Perlier::Ignore->new("$dir/broken") }, qr{broken:2: unbalanced braces},
);

done_testing;
