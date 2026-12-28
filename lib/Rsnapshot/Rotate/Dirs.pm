package Rsnapshot::Rotate::Dirs;
use Agentic::Strict;
use File::Path qw(mkpath);
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Path ();

our $VERSION = '0.01';

# The directories a rotation works in: the interval directories, the per
# backup point destination directories and the snapshot root itself.

sub touch_interval_dir {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);

	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in touch_interval()'); }

	my $interval_dir;

	if ($interval eq 'sync') {
		$interval_dir = '.sync';
	}
	else {
		$interval_dir = $interval . '.0';
	}

	# update mtime of $interval.0 to reflect the time this snapshot was taken
	Rsnapshot::Display::print_cmd( $state, "touch $config->{'snapshot_root'}/$interval_dir/");

	if (0 == $state->test_mode && -e "$config->{'snapshot_root'}/$interval_dir/") {
		my $result = utime(time(), time(), "$config->{'snapshot_root'}/$interval_dir/");
		if (0 == $result) {
			Rsnapshot::Exit::bail( $state, "Could not utime(time(), time(), \"$config->{'snapshot_root'}/$interval_dir/\");");
		}
	}
}

sub create_backup_point_dir {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);
	my $bp_ref   = shift(@_);

	# validate subroutine args
	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in create_interval_0()'); }
	if (!defined($bp_ref))   { Rsnapshot::Exit::bail( $state, 'bp_ref not defined in create_interval_0()'); }

	# create missing parent directories inside the $interval.x directory
	my @dirs = split(/\//, $$bp_ref{'dest'});
	pop(@dirs);

	# don't mkdir for dest unless we have to
	my $destpath;
	if ($interval eq 'sync') {
		$destpath = "$config->{'snapshot_root'}/.sync/" . join('/', @dirs);
	}
	else {
		$destpath = "$config->{'snapshot_root'}/$interval.0/" . join('/', @dirs);
	}

	# make sure we DON'T have a trailing slash (for mkpath)
	if ($destpath =~ m/\/$/) {
		$destpath = Rsnapshot::Path::remove_trailing_slash($destpath);
	}

	# create the directory if it doesn't exist
	if (!-e "$destpath") {
		Rsnapshot::Display::print_cmd( $state, "mkdir -m 0755 -p $destpath/");

		if (0 == $state->test_mode) {
			eval { mkpath("$destpath", 0, 0755); };
			if ($@) {
				Rsnapshot::Exit::bail( $state, "Could not mkpath(\"$destpath/\", 0, 0755);");
			}
		}
	}
}

sub create_snapshot_root {
	my $state = shift(@_);
	my $config = $state->config;

	# attempt to create the directory if it doesn't exist
	if (!-d "$config->{'snapshot_root'}") {

		# make sure no_create_root == 0
		if (defined($config->{'no_create_root'})) {
			if (1 == $config->{'no_create_root'}) {
				Rsnapshot::Log::print_err( $state, "rsnapshot refuses to create snapshot_root when no_create_root is enabled", 1);
				Rsnapshot::Log::syslog_err( $state, "rsnapshot refuses to create snapshot_root when no_create_root is enabled");
				Rsnapshot::Exit::bail( $state, );
			}
		}

		# actually create the directory
		Rsnapshot::Display::print_cmd( $state, "mkdir -m 0700 -p $config->{'snapshot_root'}/");
		if (0 == $state->test_mode) {
			eval {
				# don't pass a trailing slash to mkpath
				mkpath("$config->{'snapshot_root'}", 0, 0700);
			};
			if ($@) {
				Rsnapshot::Exit::bail( $state, 
					"Unable to create $config->{'snapshot_root'}/,\nPlease make sure you have the right permissions."
				);
			}
		}
	}
}

1;
