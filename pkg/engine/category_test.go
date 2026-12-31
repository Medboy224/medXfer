package engine

import "testing"

func TestCategoryDir(t *testing.T) {
	cases := []struct {
		name string
		want string
	}{
		{"IMG_0001.JPG", CategoryImages},
		{"Vacances/photo.heic", CategoryImages},
		{"icon.svg", CategoryImages},
		{`C:\clips\film.mkv`, CategoryVideos},
		{"video.MP4", CategoryVideos},
		{"album/01 - titre.flac", CategoryAudio},
		{"voice.opus", CategoryAudio},
		{"medXfer.apk", CategoryApps},
		{"bundle.xapk", CategoryApps},
		{"rapport.pdf", CategoryDocuments},
		{"notes.MD", CategoryDocuments},
		{"book.epub", CategoryDocuments},
		{"archive.zip", CategoryOther},
		{"binary.bin", CategoryOther},
		{"README", CategoryOther},
		{".gitignore", CategoryOther},
		{"trailing.", CategoryOther},
		{"", CategoryOther},
	}
	for _, tc := range cases {
		if got := CategoryDir(tc.name); got != tc.want {
			t.Errorf("CategoryDir(%q) = %q, want %q", tc.name, got, tc.want)
		}
	}
}
