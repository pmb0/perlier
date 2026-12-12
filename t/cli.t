use v5.26;
use warnings;
use feature qw(signatures);
use Test2::V0;
no warnings qw(experimental::signatures); # Test2::V0 turns all warnings on

use File::Path qw(make_path);
use File::Temp qw(tempdir);
use IPC::Run3 qw(run3);
use Perlier ();

my $dir = tempdir(CLEANUP => 1);
for my $f (qw(lib/A.pm lib/B/C.pm t/a.t bin/run.pl app.psgi README.md .git/hook.pl blib/lib/A.pm local/lib/X.pm)) {
  make_path($dir . '/' . ($f =~ s{/?[^/]+\z}{}r));
  open my $fh, '>', "$dir/$f" or die;
  print {$fh} "my \$x=1;\n";
}

run3 [$^X, 'script/perlier', '--check', $dir], undef, \my $out, \my $err;
is(
  [$out, [split /\n/, $err], $? >> 8],
  [
    "Checking formatting...\n",
    [
      (
        map {
          "[warn] $dir/$_"
        } qw(app.psgi bin/run.pl lib/A.pm lib/B/C.pm t/a.t)
      ),
      '[warn] Code style issues found in 5 files. Run perlier --write to fix.',
    ],
    1,
  ],
  'a directory stands for its Perl files, without hidden directories and build output',
);

run3 [$^X, 'script/perlier', '--write', "$dir/lib"], undef, \$out, \$err;
run3 [$^X, 'script/perlier', '--write', "$dir/lib/A.pm"], undef, \my $again;
run3 [$^X, 'script/perlier', '--check', "$dir/lib"], undef, \my $checked;
is([$out, $again, $checked], [
  "$dir/lib/A.pm\n$dir/lib/B/C.pm\n",
  "$dir/lib/A.pm (unchanged)\n",
  "Checking formatting...\nAll matched files use perlier code style!\n",
]);

run3 [$^X, 'script/perlier', '--version'], undef, \my $version;
is($version, "$Perlier::VERSION\n", '--version');

done_testing;
