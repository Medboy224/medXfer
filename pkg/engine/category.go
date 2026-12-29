package engine

import (
	"path"
	"strings"
)

// Fixed English receive category subfolders under the destination directory (#459, STO-10).
// Kept language-independent so changing UI locale never splits received files.
const (
	CategoryImages    = "Images"
	CategoryVideos    = "Videos"
	CategoryAudio     = "Audio"
	CategoryApps      = "Apps"
	CategoryDocuments = "Documents"
	CategoryFolders   = "Folders"
	CategoryOther     = "Other"
)

// CategoryDir returns the receive category subfolder for one file name, based on its last
// extension (case-insensitive). Always returns one of the fixed English constants.
func CategoryDir(name string) string {
	base := path.Base(strings.ReplaceAll(name, `\`, "/"))
	dot := strings.LastIndexByte(base, '.')
	if dot <= 0 || dot == len(base)-1 {
		return CategoryOther
	}
	switch strings.ToLower(base[dot+1:]) {
	case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "dng", "avif", "svg", "ico", "raw", "cr2", "nef", "arw":
		return CategoryImages
	case "mp4", "mkv", "mov", "avi", "webm", "3gp", "m4v", "ts", "wmv", "flv", "mpeg", "mpg", "ogv":
		return CategoryVideos
	case "mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "wma", "amr", "mid", "midi", "aiff", "aif", "alac":
		return CategoryAudio
	case "apk", "apks", "xapk", "apkm":
		return CategoryApps
	case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "txt", "rtf", "csv", "md", "epub", "mobi", "azw", "azw3", "fb2", "djvu", "pages", "numbers", "key":
		return CategoryDocuments
	default:
		return CategoryOther
	}
}
