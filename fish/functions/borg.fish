function borg --wraps borg
    if command -q vw-get
        BORG_PASSCOMMAND="vw-get 'server/cord/cord borg backup'" command borg $argv
    else
        command borg $argv
    end
end
