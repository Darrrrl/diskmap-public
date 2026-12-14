using Diskmap;

if (args.Length != 1 || !Guid.TryParse(args[0], out var token)) return 2;
var session = new Protocol(token);
while (Console.ReadLine() is string line)
    if (session.Handle(line) is string answer) Console.WriteLine(answer);
return 0;
