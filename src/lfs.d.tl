-- LuaFileSystem operations used by fileutils and the CLI.
local record lfs
    attributes: function(path: string, attribute: string): string, string
    mkdir: function(path: string): boolean, string
    symlinkattributes: function(path: string, attribute: string): string, string
    currentdir: function(): string
    chdir: function(path: string): boolean, string
    dir: function(path: string): (function(): string)
    rmdir: function(path: string): boolean, string
    touch: function(path: string): boolean, string
    link: function(target: string, link: string, symbolic: boolean): boolean, string
end

return lfs
