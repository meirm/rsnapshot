package Rsnapshot::Config::Directives;
use Agentic::Strict;
use Rsnapshot::Config::Directives::Backups ();
use Rsnapshot::Config::Directives::Paths ();
use Rsnapshot::Config::Directives::Flags ();
use Rsnapshot::Config::Directives::Filters ();
use Rsnapshot::Config::Directives::Values ();

our $VERSION = '0.01';

# directive name -> handler subroutine
my %HANDLER = (
	backup => \&Rsnapshot::Config::Directives::Backups::_cfg_directive_backup,
	backup_exec => \&Rsnapshot::Config::Directives::Backups::_cfg_directive_backup_exec,
	backup_script => \&Rsnapshot::Config::Directives::Backups::_cfg_directive_backup_script,
	config_version => \&Rsnapshot::Config::Directives::Paths::_cfg_directive_config_version,
	du_args => \&Rsnapshot::Config::Directives::Values::_cfg_directive_du_args,
	exclude => \&Rsnapshot::Config::Directives::Filters::_cfg_directive_exclude,
	exclude_file => \&Rsnapshot::Config::Directives::Filters::_cfg_directive_exclude_file,
	include => \&Rsnapshot::Config::Directives::Filters::_cfg_directive_include,
	include_conf => \&Rsnapshot::Config::Directives::Paths::_cfg_directive_include_conf,
	include_file => \&Rsnapshot::Config::Directives::Filters::_cfg_directive_include_file,
	interval => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_interval,
	link_dest => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_link_dest,
	lockfile => \&Rsnapshot::Config::Directives::Paths::_cfg_directive_lockfile,
	logfile => \&Rsnapshot::Config::Directives::Paths::_cfg_directive_logfile,
	loglevel => \&Rsnapshot::Config::Directives::Values::_cfg_directive_loglevel,
	no_create_root => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_no_create_root,
	one_fs => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_one_fs,
	rsync_long_args => \&Rsnapshot::Config::Directives::Values::_cfg_directive_rsync_long_args,
	rsync_numtries => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_rsync_numtries,
	rsync_short_args => \&Rsnapshot::Config::Directives::Values::_cfg_directive_rsync_short_args,
	rsync_wait_between_tries => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_rsync_wait_between_tries,
	snapshot_root => \&Rsnapshot::Config::Directives::Paths::_cfg_directive_snapshot_root,
	ssh_args => \&Rsnapshot::Config::Directives::Values::_cfg_directive_ssh_args,
	stop_on_stale_lockfile => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_stop_on_stale_lockfile,
	sync_first => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_sync_first,
	use_lazy_deletes => \&Rsnapshot::Config::Directives::Flags::_cfg_directive_use_lazy_deletes,
	verbose => \&Rsnapshot::Config::Directives::Values::_cfg_directive_verbose,
);

# the handler for one config directive, or undef for an unknown name
sub handler_for {
	my $name = shift;
	return $HANDLER{$name};
}

1;
